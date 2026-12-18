use super::{collect, read_source};
use crate::Storage;
use rusqlite::{params, Connection};
use serde_json::{json, Value};
use std::fs;
use std::io::Write;
use std::path::PathBuf;

const MIDNIGHT: i64 = 1_735_689_600;
const DAY: i64 = 86_400;
const TURN: &str = "private-turn";

fn period() -> Value {
    json!({"previousStart": MIDNIGHT-DAY,"start": MIDNIGHT, "end":MIDNIGHT+DAY,
    "boundaries":[MIDNIGHT,MIDNIGHT+DAY/2,MIDNIGHT+DAY],"salt":"ab".repeat(32)})
}

struct Fixture {
    storage: Storage,
    home: PathBuf,
}

impl Fixture {
    fn new(name: &str) -> Self {
        let home =
            std::env::temp_dir().join(format!("pulse-analytics-{}-{name}", std::process::id()));
        fs::create_dir(&home).unwrap();
        let storage = Storage::local(&home);
        fs::create_dir(storage.index.parent().unwrap()).unwrap();
        Connection::open(&storage.index).unwrap().execute_batch(
            "CREATE TABLE threads(id TEXT PRIMARY KEY, archived INTEGER, thread_source TEXT, rollout_path TEXT);"
        ).unwrap();
        Self { storage, home }
    }

    fn log(&self, id: &str, rows: impl IntoIterator<Item = Value>) {
        let file = self.home.join(id);
        let mut log = fs::File::create(&file).unwrap();
        for row in rows {
            writeln!(log, "{row}").unwrap();
        }
        Connection::open(&self.storage.index).unwrap().execute(
            "INSERT INTO threads(id,archived,thread_source,rollout_path) VALUES (?1,0,'user',?2)",
            params![id,file.to_str().unwrap()]
        ).unwrap();
    }

    fn read(&self, query: &Value) -> Value {
        let result = read_source(&self.storage, query).unwrap();
        let wire = serde_json::to_string(&result).unwrap();
        assert!(!wire.contains("private-"));
        assert!(!wire.contains(self.home.to_str().unwrap()));
        assert!(wire.len() < 1024 * 1024);
        result
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.home).unwrap();
    }
}

fn request(response: &str, at: i64, input: usize) -> Value {
    let timestamp = chrono::DateTime::from_timestamp(at, 0).unwrap();
    json!({"type":"token_usage_record","timestamp":timestamp.to_rfc3339(),
    "payload":{"model":"example","turn_id":TURN,"response_id":response,
    "usage":{"input_tokens":input,"output_tokens":100,"cached_input_tokens":500}}})
}

fn timing(name: &str, seconds: i64, tokens: i64, ttft: i64) -> [Value; 2] {
    let at = MIDNIGHT + 120;
    [
        json!({"type":"event_msg","payload":{"type":"item_completed",
        "turn_id":TURN, "item":{"id":name,"type":"AgentMessage"},
        "started_at_ms":(at-seconds)*1000,"completed_at_ms":at*1000,"content_token_count":tokens}}),
        json!({"type":"event_msg","payload":{"type":"task_complete","turn_id":TURN,
        "completed_at":at,"time_to_first_token_ms":ttft}}),
    ]
}

#[test]
fn aligned_dates_project_resolution_and_old_index() {
    let host = Fixture::new("calendar");
    host.log(
        "private-session",
        [
            request("previous", MIDNIGHT - DAY, 800),
            request("excluded-gap", MIDNIGHT - 1, 800),
            request("private-request", MIDNIGHT, 1000),
            request("private-next", MIDNIGHT + DAY / 2, 2000),
            request("excluded-end", MIDNIGHT + DAY, 800),
        ],
    );
    let mut query = period();
    query["previousEnd"] = json!(MIDNIGHT - DAY / 2);
    let run = || collect(&query, &[String::new()], |_, q| Ok(host.read(q))).unwrap();
    let result = run();
    assert_eq!(result["current"]["requests"], 2);
    assert_eq!(result["previous"]["requests"], 1);
    assert_eq!(result["buckets"][1]["totals"]["input"], 2000);
    assert_eq!(result["projects"][0]["name"], Value::Null);
    let index = Connection::open(&host.storage.index).unwrap();
    index.execute_batch(
        "ALTER TABLE threads ADD COLUMN cwd TEXT;
         ALTER TABLE threads ADD COLUMN project_id TEXT;
         UPDATE threads SET cwd='/private-home/repo/src/tools';
         CREATE TABLE projects(id TEXT PRIMARY KEY,name TEXT);
         CREATE TABLE project_roots(project_id TEXT,path TEXT);
         INSERT INTO projects VALUES('private-a','Root'),('private-b','Library');
         INSERT INTO project_roots VALUES('private-a','/private-home/repo'),('private-b','/private-home/repo/src');"
    ).unwrap();
    assert_eq!(run()["projects"][0]["name"], "Library");
    index
        .execute_batch("INSERT INTO project_roots VALUES('private-a','/private-home/repo/src')")
        .unwrap();
    assert_eq!(run()["projects"][0]["name"], Value::Null);
    index
        .execute_batch("UPDATE threads SET project_id='private-a'")
        .unwrap();
    assert_eq!(run()["projects"][0]["name"], "Root");
}

#[test]
fn overlap_conflicts_timing_and_failures() {
    let local = Fixture::new("local");
    let remote = Fixture::new("remote");
    let shared = request("private-copy", MIDNIGHT, 1000);
    local.log(
        "private-shared",
        [shared.clone(), request("private-fork", MIDNIGHT, 1000)]
            .into_iter()
            .chain(timing("private-fast", 1, 100, 320)),
    );
    remote.log(
        "private-shared",
        [
            shared,
            request("private-fork", MIDNIGHT, 3000),
            request("private-extra", MIDNIGHT, 2000),
        ]
        .into_iter()
        .chain(timing("private-slow", 9, 450, 320)),
    );
    remote.log(
        "private-different",
        [request("private-copy", MIDNIGHT, 1000)],
    );
    let sources = [String::new(), "remote".into(), "offline".into()];
    let report = collect(&period(), &sources, |id, q| match id {
        "" => Ok(local.read(q)),
        "remote" => Ok(remote.read(q)),
        _ => anyhow::bail!("offline"),
    })
    .unwrap();
    assert_eq!(report["included"], json!(["", "remote"]));
    assert_eq!(report["duplicates"], 1);
    assert_eq!(report["conflicts"], 1);
    let totals = &report["current"];
    assert_eq!(totals["requests"], 3);
    assert_eq!(totals["sessions"], 2);
    assert_eq!(totals["input"], 4000);
    assert_eq!(totals["cacheInput"], 4000);
    assert_eq!(totals["cached"], 1500);
    assert_eq!(totals["speed"], 55.);
    assert_eq!(totals["ttftMs"], 320.);
    assert_eq!(totals["ttftSamples"], 1);
    assert_eq!(&report["models"][0]["totals"], totals);
    assert_eq!(report["projects"].as_array().unwrap().len(), 2);
    let changed = collect(&period(), &sources[..2], |id, q| {
        if id.is_empty() {
            return Ok(local.read(q));
        }
        let mut page = remote.read(q);
        if q["overlap"] != json!([]) {
            page["revision"] = json!("changed");
        }
        Ok(page)
    })
    .unwrap();
    assert_eq!(changed["included"], json!([""]));
    assert_eq!(changed["current"]["requests"], 2);
}

#[test]
fn overlapping_details_span_multiple_bounded_pages() {
    let local = Fixture::new("pagination");
    let count = 3200;
    local.log(
        "private-paginated",
        (0..count).map(|n| request(&format!("private-request-{n}"), MIDNIGHT, 1000)),
    );
    let mut saw_second_page = false;
    let report = collect(&period(), &[String::new(), "replica".into()], |_, q| {
        if q["offset"] != 0 {
            saw_second_page = true
        }
        Ok(local.read(q))
    })
    .unwrap();
    assert!(saw_second_page);
    assert_eq!(report["current"]["requests"], count);
    assert_eq!(report["duplicates"], count);
}

#[test]
fn local_analysis_excludes_mirrored_remote_threads_including_unreadable_logs() {
    let host = Fixture::new("membership");
    for id in ["private-local", "private-remote", "private-missing"] {
        host.log(id, [request("private-response", MIDNIGHT, 1000)]);
    }
    fs::remove_file(host.home.join("private-missing")).unwrap();
    let read = || collect(&period(), &[String::new()], |_, query| Ok(host.read(query))).unwrap();
    assert_eq!(read()["skipped"], 1);
    let catalog = Connection::open(host.home.join(".codex/.codex-global-state.sqlite")).unwrap();
    catalog
        .execute_batch("CREATE TABLE settings(scope TEXT, key TEXT, value TEXT);")
        .unwrap();
    let membership = json!({
        "private-local":"local",
        "private-remote":"private-host",
        "private-missing":"private-host"
    });
    catalog
        .execute(
            "INSERT INTO settings VALUES ('global', 'thread-project-membership-host-ids', ?)",
            [membership.to_string()],
        )
        .unwrap();
    let report = read();
    assert_eq!(report["current"]["requests"], 1);
    assert_eq!(report["skipped"], 0);
}
