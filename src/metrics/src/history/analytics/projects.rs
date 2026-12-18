//! Project resolution is local to each reader. Only a display name and an
//! ephemeral project key leave the machine, never a working directory.
use super::{cache::ThreadKey, digest, Project, SigningKey};
use crate::Storage;
use anyhow::Result;
use rusqlite::{Connection, OpenFlags};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::path::{Component, Path, PathBuf};

fn normalize(value: &str) -> Option<PathBuf> {
    let path = Path::new(value);
    if !path.is_absolute() {
        return None;
    }
    let mut result = PathBuf::new();
    for component in path.components() {
        match component {
            Component::ParentDir => {
                result.pop();
            }
            Component::CurDir => {}
            _ => result.push(component),
        }
    }
    (result != Path::new("/")).then_some(result)
}

#[derive(Default)]
struct Projects {
    entries: HashMap<String, Project>,
    roots: HashMap<PathBuf, HashSet<String>>,
}

impl Projects {
    fn load(index: &Connection, salt: &SigningKey) -> Result<Self> {
        let mut projects = Self::default();
        let table = |name: &str| {
            index.query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?)",
                [name],
                |row| row.get::<_, bool>(0),
            )
        };
        if !table("projects")? {
            return Ok(projects);
        }
        let mut statement = index.prepare("SELECT id, name FROM projects")?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let id: String = row.get("id")?;
            let name: String = row.get("name")?;
            let Some(label) = Path::new(name.trim()).file_name().and_then(|s| s.to_str()) else {
                continue;
            };
            if !id.is_empty() && !label.contains(['\\', '\n', '\r']) {
                projects.entries.insert(
                    id.clone(),
                    Project {
                        key: digest(salt, &[b"project", id.as_bytes()]),
                        name: label.into(),
                    },
                );
            }
        }
        if table("project_roots")? {
            let mut statement = index
                .prepare("SELECT project_id, path FROM project_roots WHERE path IS NOT NULL")?;
            let mut rows = statement.query([])?;
            while let Some(row) = rows.next()? {
                let id: String = row.get("project_id")?;
                if let Some(path) = normalize(&row.get::<_, String>("path")?) {
                    projects.roots.entry(path).or_default().insert(id);
                }
            }
        }
        Ok(projects)
    }

    fn resolve(&self, explicit: Option<String>, cwd: Option<String>) -> Option<Project> {
        if let Some(project) = explicit.as_ref().and_then(|id| self.entries.get(id)) {
            return Some(project.clone());
        }
        let directory = normalize(&cwd?)?;
        let matches = directory
            .ancestors()
            .find_map(|root| self.roots.get(root))?;
        if matches.len() != 1 {
            return None;
        }
        self.entries.get(matches.iter().next()?).cloned()
    }
}

#[cfg(target_os = "macos")]
fn excluded_threads(storage: &Storage) -> Result<HashSet<String>> {
    let mut catalog = crate::remote::catalog::Catalog::default();
    if matches!(storage.source, crate::Source::Local) {
        let directory = storage.index.parent().unwrap();
        if directory.join(".codex-global-state.sqlite").try_exists()? {
            catalog.reload(directory.parent().unwrap())?;
        }
    }
    Ok(catalog.threads.into_keys().collect())
}

pub(super) struct Thread {
    pub key: String,
    pub project: Option<Project>,
}

pub(super) fn threads(storage: &Storage, salt: &SigningKey) -> Result<HashMap<ThreadKey, Thread>> {
    #[cfg(target_os = "macos")]
    let excluded = excluded_threads(storage)?;
    let index = Connection::open_with_flags(&storage.index, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    let projects = Projects::load(&index, salt)?;
    let column = |name: &str| {
        index.query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_info('threads') WHERE name=?)",
            [name],
            |row| row.get::<_, bool>(0),
        )
    };
    let columns = match (column("cwd")?, column("project_id")?) {
        (true, true) => "SELECT id, cwd, project_id FROM threads WHERE thread_source='user'",
        (true, false) => "SELECT id, cwd, NULL FROM threads WHERE thread_source='user'",
        (false, true) => "SELECT id, NULL, project_id FROM threads WHERE thread_source='user'",
        (false, false) => "SELECT id, NULL, NULL FROM threads WHERE thread_source='user'",
    };
    let mut statement = index.prepare(columns)?;
    let mut rows = statement.query([])?;
    let mut threads = HashMap::new();
    while let Some(row) = rows.next()? {
        let id: String = row.get("id")?;
        #[cfg(target_os = "macos")]
        if excluded.contains(&id) {
            continue;
        }
        let key: ThreadKey = Sha256::digest(id.as_bytes()).into();
        threads.insert(
            key,
            Thread {
                key: digest(salt, &[b"thread", &key]),
                project: projects.resolve(row.get(2)?, row.get(1)?),
            },
        );
    }
    Ok(threads)
}
