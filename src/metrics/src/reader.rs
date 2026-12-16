use crate::rollout::read_boundary;
use crate::samples::{message_duration_ms, quota_samples, QuotaSample};
use crate::session::Session;
use crate::window::{Content, Window};
use crate::{Source, Storage};
use anyhow::{ensure, Result};
use memchr::memmem;
use rusqlite::{Connection, OpenFlags, OptionalExtension};
use serde::Deserialize;
use serde_json::{json, Value};
use std::fs::File;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::os::unix::fs::{FileExt, MetadataExt};
use std::time::{Duration, Instant};
use tiktoken_rs::CoreBPE;

const BUFFER_BYTES: usize = 64 * 1024;
pub const TOKENIZER_IDLE: Duration = Duration::from_secs(60);

#[derive(Default)]
pub struct Reader {
    current: Option<Rollout>,
    tokenizer: Option<CoreBPE>,
    last_detail: Option<Instant>,
}

impl Reader {
    pub fn idle_remaining(&self) -> Option<Duration> {
        self.last_detail
            .map(|last| TOKENIZER_IDLE.saturating_sub(last.elapsed()))
    }

    pub fn release_tokenizer(&mut self) {
        self.tokenizer = None;
        self.last_detail = None;

        // macOS can keep tens of MiB in free allocator pages after dropping o200k.
        #[cfg(target_os = "macos")]
        {
            unsafe extern "C" {
                fn malloc_zone_pressure_relief(zone: *mut std::ffi::c_void, goal: usize) -> usize;
            }
            // SAFETY: malloc/malloc.h defines NULL as all zones and zero as maximal relief.
            unsafe { malloc_zone_pressure_relief(std::ptr::null_mut(), 0) };
        }
    }

    fn tokenizer(&mut self) -> Result<&CoreBPE> {
        self.last_detail = Some(Instant::now());
        match self.tokenizer {
            Some(ref encoder) => Ok(encoder),
            None => Ok(self.tokenizer.insert(tiktoken_rs::o200k_base()?)),
        }
    }

    pub fn query(&mut self, storage: &Storage, request: &Value) -> Result<Value> {
        ensure!(
            request["metrics"] == true && request.get("thread").is_some(),
            "missing thread"
        );
        let database =
            Connection::open_with_flags(&storage.index, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        if request["thread"].is_null() {
            if matches!(storage.source, Source::Remote) {
                return Ok(json!({"quotas":[]}));
            }
            return Ok(json!({"quotas":latest_quotas(&database)?}));
        }
        let Some(thread) = request["thread"].as_str().filter(|text| !text.is_empty()) else {
            return Ok(json!({"error":"会话 ID 无效。"}));
        };
        let selected = database
            .query_row(
                "SELECT rollout_path, model FROM threads
             WHERE id=? AND thread_source='user' AND archived=0",
                [thread],
                |row| {
                    let path: String = row.get("rollout_path")?;
                    let model: Option<String> = row.get("model")?;
                    Ok((path, model))
                },
            )
            .optional()?;
        let Some((path, model)) = selected else {
            return Ok(json!({"error":"未找到对应的主会话。"}));
        };
        drop(database);
        let mut file = File::open(path)?;
        let metadata = file.metadata()?;
        ensure!(metadata.is_file(), "not a regular rollout file");
        let mut rollout = match self.current.take() {
            Some(saved) if saved.matches(thread, &metadata, &mut file)? => saved,
            _ => Rollout::new(thread, &metadata),
        };
        rollout.read_appended(&mut file, metadata.len())?;
        rollout.modified = Some(metadata.modified()?);
        let mut result = rollout.session.summary();
        result["selected"] = json!(thread);
        result["compacted"] = json!(result["compactionCount"] != 0);
        rollout.window.fill_snapshot(&mut result, model);
        result["categories"] = json!({});
        result["breakdown"] = json!({});
        if request["details"] == true && rollout.window.has_measurement() {
            if rollout.detail_offset < rollout.window.measured_end {
                rollout.read_details(&mut file, self.tokenizer()?)?;
            }
            if self.tokenizer.is_some() {
                self.last_detail = Some(Instant::now());
            }
            let mut counts = rollout.content.snapshot();
            result["categories"] = counts["categories"].take();
            result["breakdown"] = counts["breakdown"].take();
        }
        // Never mix a text estimate into the measured trend, average or peak.
        if request["speedDetails"] == true && result["speed"].is_null() {
            if let Some(estimate) = &mut rollout.speed_estimate {
                if estimate.speed.is_none() {
                    estimate.read_and_count(&file, self.tokenizer()?)?;
                }
                if let Some(speed) = estimate.speed {
                    result["speed"] = json!(speed);
                    result["speedEstimated"] = json!(true);
                }
            }
        }
        self.current = Some(rollout);
        Ok(result)
    }
}

// Store the byte range, never message text. Only the speed card needs this read.
struct SpeedEstimate {
    offset: u64,
    length: usize,
    speed: Option<f64>,
}

impl SpeedEstimate {
    fn supports(record: &Value) -> bool {
        let payload = &record["payload"];
        if record["type"] != "event_msg" || payload["type"] != "item_completed" {
            return false;
        }
        if payload["item"]["type"] != "AgentMessage" || !payload["content_token_count"].is_null() {
            return false;
        }
        message_duration_ms(payload).is_some() && message_text(payload).next().is_some()
    }

    fn read_and_count(&mut self, file: &File, encoder: &CoreBPE) -> Result<()> {
        let mut line = vec![0; self.length];
        file.read_exact_at(&mut line, self.offset)?;
        let record: Value = serde_json::from_slice(&line)?;
        let payload = &record["payload"];
        let Some(duration) = message_duration_ms(payload) else {
            return Ok(());
        };
        let tokens = message_text(payload)
            .map(|text| encoder.count_ordinary(text))
            .sum::<usize>();
        if tokens > 0 {
            self.speed = Some(tokens as f64 / Duration::from_millis(duration as u64).as_secs_f64());
        }
        Ok(())
    }
}

fn message_text(payload: &Value) -> impl Iterator<Item = &str> {
    payload["item"]["content"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|part| part["text"].as_str())
        .filter(|text| !text.is_empty())
}

#[derive(Default)]
struct Rollout {
    thread: String,
    device: u64,
    inode: u64,
    offset: u64,
    boundary: [u8; 32],
    modified: Option<std::time::SystemTime>,
    session: Session,
    window: Window,
    detail_offset: u64,
    content: Content,
    speed_estimate: Option<SpeedEstimate>,
}

impl Rollout {
    fn new(thread: &str, metadata: &std::fs::Metadata) -> Self {
        Self {
            thread: thread.to_owned(),
            device: metadata.dev(),
            inode: metadata.ino(),
            ..Self::default()
        }
    }

    fn matches(&self, thread: &str, metadata: &std::fs::Metadata, file: &mut File) -> Result<bool> {
        if thread != self.thread
            || metadata.dev() != self.device
            || metadata.ino() != self.inode
            || metadata.len() < self.offset
        {
            return Ok(false);
        }
        if metadata.len() == self.offset {
            return Ok(self.modified == Some(metadata.modified()?));
        }
        Ok(self.offset == 0 || read_boundary(file, self.offset)? == self.boundary)
    }

    fn read_appended(&mut self, file: &mut File, size: u64) -> Result<()> {
        if size == self.offset {
            return Ok(());
        }
        self.offset = scan(file, self.offset, size, |offset, line| {
            if skip_body(line) {
                return Ok(());
            }
            let record: Value = serde_json::from_slice(line)?;
            if !self.session.consume(&record)? {
                return Ok(());
            }
            if SpeedEstimate::supports(&record) {
                self.speed_estimate = Some(SpeedEstimate {
                    offset,
                    length: line.len(),
                    speed: None,
                });
            }
            if record["type"] == "compacted" {
                self.window = Window::default();
                self.content = Content::default();
                self.detail_offset = offset;
            } else {
                self.window.consume(&record, offset)?;
            }
            Ok(())
        })?;
        self.boundary = read_boundary(file, self.offset)?;
        Ok(())
    }

    // Only read classified text on demand, through the request that was actually measured.
    fn read_details(&mut self, file: &mut File, encoder: &CoreBPE) -> Result<()> {
        let end = self.window.measured_end;
        self.detail_offset = scan(file, self.detail_offset, end, |_, line| {
            if memmem::find(line, br#""response_item""#).is_none()
                && memmem::find(line, br#""compacted""#).is_none()
            {
                return Ok(());
            }
            let record: Value = serde_json::from_slice(line)?;
            let payload = &record["payload"];
            match record["type"].as_str() {
                Some("response_item") => self.content.consume(payload, encoder)?,
                Some("compacted") => {
                    if let Some(items) = payload["replacement_history"].as_array() {
                        for item in items {
                            self.content.consume(item, encoder)?;
                        }
                    }
                }
                _ => {}
            }
            Ok(())
        })?;
        ensure!(self.detail_offset == end, "incomplete measured window");
        Ok(())
    }
}

fn scan(
    file: &mut File,
    start: u64,
    end: u64,
    mut consume: impl FnMut(u64, &[u8]) -> Result<()>,
) -> Result<u64> {
    file.seek(SeekFrom::Start(start))?;
    let mut input = BufReader::with_capacity(BUFFER_BYTES, file.take(end - start));
    let mut offset = start;
    let mut line = Vec::new();
    loop {
        line.clear();
        let count = input.read_until(b'\n', &mut line)?;
        if !line.ends_with(b"\n") {
            break;
        }
        consume(offset, &line)?;
        offset += count as u64;
    }
    Ok(offset)
}

#[derive(Deserialize)]
struct Header {
    r#type: String,
    payload: PayloadHeader,
}
#[derive(Deserialize)]
struct PayloadHeader {
    r#type: String,
    item: Option<ItemHeader>,
}
#[derive(Deserialize)]
struct ItemHeader {
    r#type: String,
}

// Skip large tool results during summary scans only after checking the outer record.
fn skip_body(line: &[u8]) -> bool {
    if memmem::find(line, br#""response_item""#).is_none()
        && memmem::find(line, br#""item_completed""#).is_none()
    {
        return false;
    }
    let Ok(header) = serde_json::from_slice::<Header>(line) else {
        return false;
    };
    if header.r#type == "response_item" {
        return true;
    }
    header.r#type == "event_msg"
        && header.payload.r#type == "item_completed"
        && header
            .payload
            .item
            .is_some_and(|item| item.r#type != "AgentMessage")
}

// Scan backwards until the newest complete quota record. Large unrelated lines
// only occupy one block. Overlap covers a marker split between two blocks.
fn last_quota_in_log(file: &File) -> Result<Vec<QuotaSample>> {
    const MARKER: &[u8] = br#""rate_limits""#;
    let metadata = file.metadata()?;
    ensure!(metadata.is_file(), "not a regular rollout file");
    let size = metadata.len();
    let mut block_end = size;
    let mut buffer = vec![0; BUFFER_BYTES + MARKER.len() - 1];
    let mut line_end = None;
    let mut matched = false;
    while block_end > 0 {
        let block_start = block_end.saturating_sub(BUFFER_BYTES as u64);
        let width = (block_end - block_start) as usize;
        let read_size = buffer.len().min((size - block_start) as usize);
        let block = &mut buffer[..read_size];
        file.read_exact_at(block, block_start)?;
        let mut right = block.len();
        loop {
            let newline = memchr::memrchr(b'\n', &block[..right.min(width)]);
            let left = newline.map_or(0, |index| index + 1);
            matched |= memmem::find(&block[left..right], MARKER).is_some();
            if newline.is_none() && block_start > 0 {
                break;
            }

            let start = block_start + left as u64;
            if let Some(end) = line_end.filter(|_| matched) {
                let mut line = vec![0; (end - start) as usize];
                file.read_exact_at(&mut line, start)?;
                let samples = quota_samples(&serde_json::from_slice(&line)?)?;
                if !samples.is_empty() {
                    return Ok(samples);
                }
            }
            let Some(index) = newline else { break };
            line_end = Some(block_start + index as u64);
            matched = false;
            right = index;
        }
        block_end = block_start;
    }
    Ok(Vec::new())
}

fn latest_quotas(database: &Connection) -> Result<Vec<QuotaSample>> {
    let mut statement = database.prepare(
        "SELECT rollout_path,updated_at_ms FROM threads
        WHERE thread_source='user' AND archived=0 ORDER BY updated_at_ms DESC",
    )?;
    let mut rows = statement.query([])?;
    let mut latest: Vec<QuotaSample> = Vec::new();
    while let Some(row) = rows.next()? {
        let updated: Option<i64> = row.get(1)?;
        if let (Some(sample), Some(at)) = (latest.first(), updated) {
            if at < sample.at {
                break;
            }
        }
        let path: String = row.get(0)?;
        let file = match File::open(path) {
            Ok(file) => file,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
            Err(error) => return Err(error.into()),
        };
        let samples = last_quota_in_log(&file)?;
        if let Some(sample) = samples.first() {
            if latest.first().is_none_or(|prior| prior.at < sample.at) {
                latest = samples;
            }
        }
    }
    Ok(latest)
}
