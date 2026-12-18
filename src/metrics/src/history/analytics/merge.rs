use super::{Counts, Page, Range, Reading};
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

#[derive(Default)]
struct Totals {
    counts: Counts,
    sessions: HashSet<String>,
}

impl Totals {
    fn record(&mut self, row: &Reading) -> Result<()> {
        if row.counts.requests > 0 {
            self.sessions.insert(row.thread.clone());
        }
        self.counts.add(&row.counts)
    }

    fn tokens(&self) -> u64 {
        self.counts.input + self.counts.output
    }

    fn report(self) -> Value {
        let data = self.counts;
        let speed =
            (data.duration > 0).then(|| data.generated as f64 * 1000. / data.duration as f64);
        let latency = (data.turns > 0).then(|| data.latency as f64 / data.turns as f64);
        json!({
            "input":data.input, "output":data.output,
            "cacheInput":data.cache_input, "cached":data.cached,
            "requests":data.requests, "sessions":self.sessions.len(),
            "speed":speed, "samples":data.samples,
            "ttftMs":latency, "ttftSamples":data.turns
        })
    }
}

#[derive(Default)]
struct Bucket {
    totals: Totals,
    by_model: BTreeMap<String, u64>,
}

#[derive(Default)]
struct Breakdown {
    totals: Totals,
    buckets: BTreeMap<i64, Bucket>,
    models: BTreeMap<String, Totals>,
}

impl Breakdown {
    fn record(&mut self, at: i64, row: &Reading) -> Result<()> {
        self.totals.record(row)?;
        let bucket = self.buckets.entry(at).or_default();
        bucket.totals.record(row)?;
        if let Some(model) = &row.model {
            self.models.entry(model.clone()).or_default().record(row)?;
            if row.counts.requests > 0 {
                *bucket.by_model.entry(model.clone()).or_default() +=
                    row.counts.input + row.counts.output;
            }
        }
        Ok(())
    }

    fn report(self, totals_field: &str) -> Value {
        let mut models: Vec<_> = self.models.into_iter().collect();
        models.sort_by_key(|(_, totals)| std::cmp::Reverse(totals.tokens()));
        let models: Vec<_> = models
            .into_iter()
            .map(|(name, totals)| json!({"name":name, "totals":totals.report()}))
            .collect();
        let buckets: Vec<_> = self
            .buckets
            .into_iter()
            .map(|(at, bucket)| {
                let model = bucket
                    .by_model
                    .into_iter()
                    .max_by_key(|(_, tokens)| *tokens)
                    .map(|(name, _)| name);
                json!({"at":at,"totals":bucket.totals.report(),"model":model})
            })
            .collect();
        json!({(totals_field): self.totals.report(), "buckets":buckets, "models":models})
    }
}

struct ProjectUsage {
    source: String,
    name: Option<String>,
    usage: Breakdown,
}

#[derive(Default)]
struct Report {
    current: Breakdown,
    previous: Totals,
    projects: BTreeMap<String, ProjectUsage>,
    duplicates: usize,
    conflicts: usize,
    skipped: usize,
    included: Vec<String>,
}

impl Report {
    fn record(&mut self, source: &str, range: &Range, row: Reading) -> Result<()> {
        let Some(bucket) = range.bucket(row.at) else {
            anyhow::bail!("out of range")
        };
        if bucket == range.previous_start {
            return self.previous.record(&row);
        }
        self.current.record(bucket, &row)?;
        let project = row.project.as_ref();
        let id = format!("{source}:{}", project.map_or("", |p| p.key.as_str()));
        let project = self.projects.entry(id).or_insert_with(|| ProjectUsage {
            source: source.to_owned(),
            name: project.map(|p| p.name.clone()),
            usage: Breakdown::default(),
        });
        project.usage.record(bucket, &row)
    }

    fn finish(self) -> Value {
        let mut projects: Vec<_> = self.projects.into_iter().collect();
        projects.sort_by(|(_, left), (_, right)| {
            right
                .usage
                .totals
                .tokens()
                .cmp(&left.usage.totals.tokens())
                .then_with(|| left.name.cmp(&right.name))
        });
        let projects: Vec<_> = projects
            .into_iter()
            .map(|(id, project)| {
                let mut output = project.usage.report("totals");
                output["id"] = json!(id);
                output["name"] = json!(project.name);
                output["source"] = json!(project.source);
                output
            })
            .collect();
        let mut report = self.current.report("current");
        report["previous"] = self.previous.report();
        report["included"] = json!(self.included);
        report["projects"] = Value::Array(projects);
        report["duplicates"] = json!(self.duplicates);
        report["conflicts"] = json!(self.conflicts);
        report["skipped"] = json!(self.skipped);
        report
    }
}

fn valid_key(key: &str) -> bool {
    key.len() == 64 && key.bytes().all(|b| b.is_ascii_hexdigit())
}

fn read_pages(
    fetch: &mut impl FnMut(&str, &Value) -> Result<Value>,
    source: &str,
    range: &Range,
    overlap: &BTreeSet<&str>,
) -> Result<Page> {
    let mut query = json!({"analytics":true, "range":range, "overlap":overlap});
    let mut output = Page::default();
    let mut check = Counts::default();
    loop {
        query["offset"] = json!(output.rows.len());
        let page: Page = serde_json::from_value(fetch(source, &query)?)?;
        ensure!(page.offset == output.rows.len());
        if output.rows.is_empty() {
            output.skipped = page.skipped;
            output.revision = page.revision;
        } else {
            ensure!(page.revision == output.revision);
        }
        for row in &page.rows {
            ensure!(
                valid_key(&row.thread) && row.project.as_ref().is_none_or(|p| valid_key(&p.key))
            );
            let bucket = range.bucket(row.at);
            ensure!(bucket.is_some());
            let data = &row.counts;
            ensure!(data.cached <= data.cache_input && data.cache_input <= data.input);
            ensure!((data.duration == 0) == (data.samples == 0));
            check.add(data)?;
            if overlap.is_empty() {
                ensure!(row.key.is_none() && bucket == Some(row.at));
            } else {
                ensure!(overlap.contains(row.thread.as_str()));
                ensure!(row.key.as_deref().is_some_and(valid_key));
                ensure!(matches!(
                    (data.requests, data.samples, data.turns),
                    (1, 0, 0) | (0, 1, 0) | (0, 0, 1)
                ));
            }
        }
        ensure!(!page.more || !page.rows.is_empty());
        output.rows.extend(page.rows);
        if !page.more {
            return Ok(output);
        }
    }
}

// Never replace a complete summary with partial details if a reader's
// index changed while fetching pages or between phases.
fn overlap_counts(rows: &[Reading], overlap: &BTreeSet<&str>) -> Result<HashMap<String, Counts>> {
    let mut totals = HashMap::<String, Counts>::new();
    for row in rows {
        if overlap.contains(row.thread.as_str()) {
            totals
                .entry(row.thread.clone())
                .or_default()
                .add(&row.counts)?;
        }
    }
    Ok(totals)
}

fn expand_shared(
    fetch: &mut impl FnMut(&str, &Value) -> Result<Value>,
    source: &str,
    range: &Range,
    mut page: Page,
    shared: &HashSet<String>,
) -> Result<Page> {
    let overlap: BTreeSet<_> = page
        .rows
        .iter()
        .filter(|r| shared.contains(&r.thread))
        .map(|r| r.thread.as_str())
        .collect();
    if overlap.is_empty() {
        return Ok(page);
    }
    let details = read_pages(fetch, source, range, &overlap)?;
    ensure!(details.revision == page.revision);
    ensure!(overlap_counts(&page.rows, &overlap)? == overlap_counts(&details.rows, &overlap)?);
    page.rows.retain(|r| !shared.contains(&r.thread));
    page.rows.extend(details.rows);
    Ok(page)
}

pub(crate) fn collect(
    request: &Value,
    sources: &[String],
    mut fetch: impl FnMut(&str, &Value) -> Result<Value>,
) -> Result<Value> {
    let range: Range = serde_json::from_value(request.clone())?;
    range.check()?;
    let mut summaries = Vec::new();
    let mut seen = HashSet::new();
    let mut shared = HashSet::new();
    for source in sources {
        let Ok(summary) = read_pages(&mut fetch, source, &range, &BTreeSet::new()) else {
            continue;
        };
        let threads: HashSet<_> = summary.rows.iter().map(|row| &row.thread).collect();
        for thread in threads {
            if !seen.insert(thread.clone()) {
                shared.insert(thread.clone());
            }
        }
        summaries.push((source, summary));
    }
    let mut report = Report::default();
    let mut unique = HashMap::<String, Option<(&str, Reading)>>::new();
    for (source, summary) in summaries {
        let Ok(page) = expand_shared(&mut fetch, source, &range, summary, &shared) else {
            continue;
        };
        report.included.push(source.clone());
        report.skipped = report
            .skipped
            .checked_add(page.skipped)
            .context("invalid skipped count")?;
        for mut row in page.rows {
            let Some(key) = row.key.take() else {
                report.record(source, &range, row)?;
                continue;
            };
            // The item HMAC includes both thread and record type. Use the
            // first source for identical replicas. Omit all copies on conflict.
            use std::collections::hash_map::Entry;
            match unique.entry(key) {
                Entry::Vacant(entry) => {
                    entry.insert(Some((source, row)));
                }
                Entry::Occupied(mut entry) => {
                    let Some((_, old)) = entry.get() else {
                        continue;
                    };
                    if old.thread == row.thread
                        && old.at == row.at
                        && old.counts == row.counts
                        && old.model == row.model
                    {
                        report.duplicates += row.counts.requests as usize;
                    } else {
                        report.conflicts += 1;
                        entry.insert(None);
                    }
                }
            }
        }
    }
    for (source, row) in unique.into_values().flatten() {
        report.record(source, &range, row)?;
    }
    Ok(report.finish())
}
