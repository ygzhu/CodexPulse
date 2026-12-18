use super::Failure;
use serde_json::Value;
use std::collections::VecDeque;
use std::sync::{Arc, Mutex, MutexGuard};

// The stdin reader can interrupt a matching SSH operation even while the
// statistics thread is waiting for SSH. Only that worker changes grants.
#[derive(Default, Clone)]
pub(crate) struct NativeCommands(Arc<Mutex<VecDeque<Option<Value>>>>);

fn revokes(command: &Value) -> bool {
    matches!(
        command["action"].as_str(),
        Some("revoke" | "uninstall" | "forget" | "disable")
    ) && command["hostId"].is_string()
        && command["alias"].is_string()
}

impl NativeCommands {
    pub fn enqueue(&self, command: Value) {
        let mut queue = self.0.lock().unwrap();
        if revokes(&command) {
            // Leave an empty slot for each existing worker notification. Later
            // approvals must stay behind the requests queued before them.
            for slot in &mut *queue {
                let Some(prior) = slot else { continue };
                if prior["hostId"] == command["hostId"]
                    && prior["alias"] == command["alias"]
                    && matches!(
                        prior["action"].as_str(),
                        Some("authorize" | "autoUpdate" | "enable" | "test")
                    )
                {
                    *slot = None;
                }
            }
        }
        queue.push_back(Some(command));
    }

    pub fn take_revocation(&self) -> Option<Value> {
        let mut queue = self.0.lock().unwrap();
        queue
            .iter_mut()
            .find(|slot| slot.as_ref().is_some_and(revokes))?
            .take()
    }

    pub fn next_command(&self) -> Option<Value> {
        self.0.lock().unwrap().pop_front().flatten()
    }

    // An aggregate can cover several grants. Do not deliver even a partial
    // result after the user has withdrawn one of the requested permissions.
    pub(super) fn analysis_permission(
        &self,
        request: &Value,
        targets: &std::collections::BTreeMap<String, String>,
    ) -> Option<MutexGuard<'_, VecDeque<Option<Value>>>> {
        let queue = self.0.lock().unwrap();
        for command in queue.iter().flatten() {
            if command["action"] == "cancelAnalysis" && command["request"] == *request {
                return None;
            }
            if revokes(command) {
                let id = command["hostId"].as_str()?;
                if targets
                    .get(id)
                    .is_some_and(|alias| command["alias"] == *alias)
                {
                    return None;
                }
            }
        }
        Some(queue)
    }

    // Hold the lock across the last grant write / reply send so that a revoke
    // accepted before it cannot be overtaken by a stale result.
    pub(super) fn permission(
        &self,
        id: &str,
        alias: &str,
    ) -> Result<MutexGuard<'_, VecDeque<Option<Value>>>, Failure> {
        let queue = self.0.lock().unwrap();
        if queue
            .iter()
            .flatten()
            .any(|command| revokes(command) && command["hostId"] == id && command["alias"] == alias)
        {
            return Err(Failure::error("正在停用或撤销此机器的授权。"));
        }
        Ok(queue)
    }
}
