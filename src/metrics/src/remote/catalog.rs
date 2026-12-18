use anyhow::{ensure, Result};
use rusqlite::{Connection, OpenFlags};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, HashMap};
use std::fs::{self, DirBuilder, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
use std::path::Path;
use std::time::{Duration, SystemTime};

const CONNECTIONS: &str = "codex-managed-remote-connections";
const MEMBERSHIP: &str = "thread-project-membership-host-ids";
const GRANTS: &str = "Library/Application Support/io.github.ygzhu.codex-pulse/remote-grants.json";

#[derive(PartialEq)]
struct Stamp {
    inode: u64,
    modified: SystemTime,
}

fn stamp(path: &Path) -> io::Result<Option<Stamp>> {
    match fs::metadata(path) {
        Ok(stat) => Ok(Some(Stamp {
            inode: stat.ino(),
            modified: stat.modified()?,
        })),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error),
    }
}

fn valid_alias(alias: &str) -> bool {
    !alias.is_empty()
        && !alias.starts_with(['-', '.'])
        && alias
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"_.-".contains(&byte))
}

pub(super) fn valid_digest(digest: &str) -> bool {
    digest.len() == 64
        && digest
            .bytes()
            .all(|byte| byte.is_ascii_digit() || matches!(byte, b'a'..=b'f'))
}

#[derive(Default)]
pub(super) struct Catalog {
    database: Option<Stamp>,
    wal: Option<Stamp>,
    pub hosts: BTreeMap<String, String>,
    pub threads: HashMap<String, String>,
}

impl Catalog {
    // Commit both settings together. Failed refreshes must not route a known remote thread locally.
    pub fn reload(&mut self, home: &Path) -> Result<bool> {
        let path = home.join(".codex/.codex-global-state.sqlite");
        let database = stamp(&path)?;
        let wal = stamp(&path.with_extension("sqlite-wal"))?;
        if database == self.database && wal == self.wal {
            return Ok(false);
        }
        ensure!(database.is_some(), "catalog unavailable");
        let connection = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        connection.busy_timeout(Duration::from_millis(1500))?;
        let mut statement = connection
            .prepare("SELECT key, value FROM settings WHERE scope='global' AND key IN (?1, ?2)")?;
        let mut rows = statement.query([CONNECTIONS, MEMBERSHIP])?;
        let mut hosts = BTreeMap::new();
        let mut threads = HashMap::new();
        while let Some(row) = rows.next()? {
            let key: String = row.get(0)?;
            let value: String = row.get(1)?;
            if key == CONNECTIONS {
                let records: Vec<Value> = serde_json::from_str(&value)?;
                for record in records {
                    let Some(id) = record["hostId"].as_str() else {
                        continue;
                    };
                    let Some(alias) = record["alias"].as_str() else {
                        continue;
                    };
                    if !id.is_empty() && id != "local" && valid_alias(alias) {
                        hosts.insert(id.to_owned(), alias.to_owned());
                    }
                }
            } else {
                let mappings: HashMap<String, Value> = serde_json::from_str(&value)?;
                for (thread, host) in mappings {
                    if let Value::String(id) = host {
                        if id != "local" && !id.is_empty() {
                            threads.insert(thread, id);
                        }
                    }
                }
            }
        }
        *self = Self {
            database,
            wal,
            hosts,
            threads,
        };
        Ok(true)
    }
}

#[derive(Serialize, Deserialize, Clone)]
#[serde(rename_all = "camelCase")]
pub(super) struct Grant {
    pub id: String,
    pub alias: String,
    pub login: String,
    pub fingerprint: String,
    pub digest: String,
    pub auto_update: bool,
    #[serde(default)]
    pub disabled: bool,
    pub last_connected_at: Option<i64>,
}

pub(super) fn load_grants(home: &Path) -> Result<Vec<Grant>> {
    let bytes = match fs::read(home.join(GRANTS)) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(error.into()),
    };
    let records: Vec<Grant> = serde_json::from_slice(&bytes)?;
    for grant in &records {
        ensure!(
            valid_alias(&grant.alias) && valid_digest(&grant.digest),
            "invalid grant"
        );
    }
    Ok(records)
}

pub(super) fn save_grants(home: &Path, records: &[&Grant]) -> Result<()> {
    let path = home.join(GRANTS);
    let directory = path.parent().expect("grants directory");
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(directory)?;
    let temporary = path.with_extension(format!("json.{}.tmp", std::process::id()));
    let bytes = serde_json::to_vec(records)?;
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&temporary)?;
    let result = file
        .write_all(&bytes)
        .and_then(|_| fs::rename(&temporary, path));
    if result.is_err() {
        let _ = fs::remove_file(temporary);
    }
    Ok(result?)
}
