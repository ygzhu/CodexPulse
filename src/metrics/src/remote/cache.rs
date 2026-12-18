//! Last successful dashboard totals per remote host and reporting period.
use super::catalog::Grant;
use crate::Storage;
use anyhow::{ensure, Result};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::fs::DirBuilder;
use std::os::unix::fs::DirBuilderExt;
use std::path::Path;

// Explicitly project the remote reply at every level. Quotas, account and
// conversation data must never enter the Mac's offline history.
#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Summary {
    sessions: i64,
    requests: Option<i64>,
    input: i64,
    output: i64,
    cache_input: i64,
    cached: i64,
    speed: Option<f64>,
    skipped: i64,
    buckets: Vec<Bucket>,
    models: Vec<Model>,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Bucket {
    at: i64,
    input: i64,
    output: i64,
    cached: Option<i64>,
    utc_offset_seconds: Option<i32>,
}

#[derive(Deserialize, Serialize)]
struct Model {
    name: String,
    tokens: i64,
}

pub(super) struct Cached {
    pub snapshot: Value,
    pub saved_at: i64,
}

fn open(home: &Path) -> Result<Connection> {
    let directory = Storage::local(home).cache;
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&directory)?;
    let connection = Connection::open(directory.join("remote-history.sqlite"))?;
    connection.execute_batch(
        "CREATE TABLE IF NOT EXISTS summaries (
            host BLOB NOT NULL, identity BLOB NOT NULL, days INTEGER NOT NULL,
            saved_at INTEGER NOT NULL, summary BLOB NOT NULL,
            PRIMARY KEY(host, days)
        ) WITHOUT ROWID",
    )?;
    Ok(connection)
}

fn identity(grant: &Grant) -> Result<[u8; 32]> {
    let fields = [&grant.alias, &grant.login, &grant.fingerprint];
    Ok(Sha256::digest(serde_json::to_vec(&fields)?).into())
}

pub(super) fn store(home: &Path, grant: &Grant, days: i64, snapshot: &Value) -> Result<()> {
    ensure!(matches!(days, 0 | 1 | 7 | 30), "unsupported usage period");
    ensure!(snapshot["error"].is_null(), "failed remote query");
    let summary = Summary::deserialize(snapshot)?;
    let encoded = serde_json::to_vec(&summary)?;
    open(home)?.execute(
        "INSERT OR REPLACE INTO summaries (host, identity, days, saved_at, summary)
         VALUES (?, ?, ?, unixepoch(), ?)",
        params![
            Sha256::digest(&grant.id).as_slice(),
            identity(grant)?,
            days,
            encoded
        ],
    )?;
    Ok(())
}

pub(super) fn load(home: &Path, grant: &Grant, days: i64) -> Result<Option<Cached>> {
    let connection = open(home)?;
    let mut query = connection.prepare(
        "SELECT saved_at, summary FROM summaries WHERE host=? AND identity=? AND days=?",
    )?;
    let mut rows = query.query(params![
        Sha256::digest(&grant.id).as_slice(),
        identity(grant)?,
        days
    ])?;
    let Some(row) = rows.next()? else {
        return Ok(None);
    };
    let encoded: Vec<u8> = row.get("summary")?;
    let summary: Summary = serde_json::from_slice(&encoded)?;
    let mut snapshot = serde_json::to_value(summary)?;
    snapshot["source"] = json!("offline");
    snapshot["quotas"] = json!([]);
    snapshot["account"] = Value::Null;
    Ok(Some(Cached {
        snapshot,
        saved_at: row.get("saved_at")?,
    }))
}

pub(super) fn clear(home: &Path, id: &str) -> Result<()> {
    open(home)?.execute(
        "DELETE FROM summaries WHERE host=?",
        [Sha256::digest(id).as_slice()],
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::remote::tests::Fixture;

    fn grant() -> Grant {
        serde_json::from_value(json!({
            "id": "ssh:private-host",
            "alias": "private-alias",
            "login": "private-login",
            "fingerprint": "private-fingerprint",
            "digest": "0".repeat(64),
            "autoUpdate": true
        }))
        .unwrap()
    }

    fn empty_summary() -> Value {
        json!({
            "sessions": 0, "input": 0, "output": 0, "cacheInput": 0, "cached": 0,
            "speed": null, "skipped": 0, "models": [], "buckets": [],
            "source": "none", "quotas": [], "account": null
        })
    }

    #[test]
    fn only_dashboard_totals_reach_disk() -> Result<()> {
        let fixture = Fixture::new();
        let grant = grant();
        let snapshot = json!({
            "sessions": 1, "requests": 3, "input": 1000, "output": 100, "cacheInput": 1000,
            "cached": 800, "speed": 50.0, "skipped": 0,
            "models": [{"name":"sample-model", "tokens":1100, "extra":"private-model-data"}],
            "buckets": [{"at":1735689600, "input":1000, "output":100, "cached":800,
                         "utcOffsetSeconds":-28800, "messages":["private-message"]}],
            "source": "current", "account": "private-account",
            "quotas": [{"title":"private-quota"}], "tool": "private-output"
        });
        let start = chrono::Utc::now().timestamp();
        store(&fixture.home, &grant, 7, &snapshot)?;
        let cached = load(&fixture.home, &grant, 7)?.unwrap();
        assert!((start..=chrono::Utc::now().timestamp()).contains(&cached.saved_at));
        assert_eq!(cached.snapshot["source"], "offline");
        assert_eq!(cached.snapshot["requests"], 3);
        assert_eq!(cached.snapshot["quotas"], json!([]));
        assert_eq!(cached.snapshot["account"], Value::Null);
        assert_eq!(
            cached.snapshot["models"],
            json!([{"name":"sample-model","tokens":1100}])
        );
        assert_eq!(cached.snapshot["buckets"][0]["utcOffsetSeconds"], -28800);
        assert_eq!(cached.snapshot["cacheInput"], 1000);
        let bytes = std::fs::read(
            Storage::local(&fixture.home)
                .cache
                .join("remote-history.sqlite"),
        )?;
        assert!(!String::from_utf8_lossy(&bytes).contains("private-"));
        Ok(())
    }

    #[test]
    fn only_the_matching_grant_and_period_can_read_the_latest_success() -> Result<()> {
        let fixture = Fixture::new();
        let home = &fixture.home;
        let grant = grant();
        let mut other = grant.clone();
        other.id = "ssh:other".into();
        let mut summary = empty_summary();
        assert!(load(home, &grant, 1)?.is_none());
        store(home, &grant, 1, &summary)?;
        assert_eq!(load(home, &grant, 1)?.unwrap().snapshot["sessions"], 0);
        assert!(load(home, &grant, 30)?.is_none());
        assert!(load(home, &other, 1)?.is_none());
        for field in ["alias", "login", "fingerprint"] {
            let mut changed = serde_json::to_value(&grant)?;
            changed[field] = json!("changed");
            assert!(load(home, &serde_json::from_value(changed)?, 1)?.is_none());
        }
        store(home, &other, 1, &summary)?;
        store(home, &grant, 0, &summary)?;
        summary["skipped"] = json!(1);
        store(home, &grant, 1, &summary)?;
        assert!(store(home, &grant, 1, &json!({"error":"offline"})).is_err());
        assert_eq!(load(home, &grant, 1)?.unwrap().snapshot["skipped"], 1);
        assert_eq!(load(home, &grant, 0)?.unwrap().snapshot["skipped"], 0);
        clear(home, &grant.id)?;
        assert!(load(home, &grant, 1)?.is_none());
        assert!(load(home, &grant, 0)?.is_none());
        assert!(load(home, &other, 1)?.is_some());
        Ok(())
    }
}
