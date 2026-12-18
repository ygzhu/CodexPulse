use super::catalog::{valid_digest, Grant};
use super::{Failure, NativeCommands, Status};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::fs;
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

const CANCEL_INTERVAL: Duration = Duration::from_millis(100);
const COMMAND_TIMEOUT: Duration = Duration::from_secs(15);
const UPLOAD_TIMEOUT: Duration = Duration::from_secs(60);
const MAX_REPLY: usize = 1024 * 1024;
const CONNECTION_ERROR: &str = "SSH 连接失败，请在终端检查此主机的 SSH 配置。";
const PROTOCOL_ERROR: &str = "远程统计响应无效。";
const PACKAGE_ERROR: &str = "安装包缺少有效的远程组件校验值。";

// OpenSSH diagnostics may include account names, paths and addresses. Only
// report a fixed reason, with identity failures taking priority over retries.
fn connection_failure(log: &[u8], elapsed: Duration, fallback: Failure) -> Failure {
    let log = String::from_utf8_lossy(log).to_ascii_lowercase();
    if log.contains("remote host identification has changed")
        || log.contains("host key verification failed")
        || log.contains("offending key")
    {
        return Failure {
            status: Status::Changed,
            message: "SSH 主机密钥未受信任或已改变，请核实主机身份后重新授权。",
        };
    }
    if log.contains("permission denied (")
        || log.contains("authentication failed")
        || log.contains("too many authentication failures")
        || log.contains("no more authentication methods to try")
    {
        return Failure {
            status: Status::Auth,
            message: "SSH 认证失败，请在终端检查登录用户与密钥，确认可免交互登录。",
        };
    }
    let reason = if log.contains("connection refused") {
        "SSH 连接被拒绝，请检查机器是否运行、端口和 SSH 服务。"
    } else if log.contains("could not resolve hostname") {
        "无法解析 SSH 主机名，请检查别名配置和 DNS。"
    } else if log.contains("timed out") || elapsed >= COMMAND_TIMEOUT {
        "SSH 连接超时，请检查网络和机器状态。"
    } else if log.contains("no route to host") || log.contains("network is unreachable") {
        "SSH 主机网络不可达，请检查网络和路由。"
    } else if log.contains("connection closed") || log.contains("connection reset") {
        "SSH 连接已断开，请检查机器状态后重试。"
    } else {
        return fallback;
    };
    Failure::offline(reason)
}

pub(super) fn ssh_command(alias: &str, resources: &Path) -> io::Result<Command> {
    let script = fs::read_to_string(resources.join("host/remote.sh"))?;
    let mut command = Command::new("/usr/bin/ssh");
    command.args([
        "-T",
        "-oLogLevel=DEBUG1",
        "-oBatchMode=yes",
        "-oStrictHostKeyChecking=yes",
        "-oUpdateHostKeys=no",
        "-oControlPath=none",
        "-oClearAllForwardings=yes",
        "-oForwardAgent=no",
        "-oForwardX11=no",
        "-oPermitLocalCommand=no",
        "-oConnectTimeout=10",
        "-oServerAliveInterval=15",
        "-oServerAliveCountMax=2",
        "-oFingerprintHash=sha256",
        "--",
        alias,
    ]);
    // OpenSSH passes the command through the login shell. Only the fixed bundled
    // script is shell-quoted here. All request data travels through stdin.
    command.arg(format!("exec sh -c '{}'", script.replace('\'', "'\\''")));
    Ok(command)
}

#[derive(Clone, Copy)]
pub(super) enum Operation<'a> {
    Authorize { auto_update: bool },
    Resume(&'a Grant),
    Test(&'a Grant),
    Uninstall(&'a Grant),
}

pub(super) struct Session {
    child: Child,
    commands: NativeCommands,
    id: String,
    alias: String,
    diagnostics: Option<Vec<u8>>,
    pub last_used: Instant,
}

impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl Session {
    pub fn spawn(
        mut command: Command,
        commands: NativeCommands,
        id: &str,
        alias: &str,
    ) -> Result<Self, Failure> {
        let child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|_| Failure::error(CONNECTION_ERROR))?;
        let session = Self {
            child,
            commands,
            id: id.to_owned(),
            alias: alias.to_owned(),
            diagnostics: Some(Vec::new()),
            last_used: Instant::now(),
        };
        for fd in [
            session.child.stdin.as_ref().unwrap().as_raw_fd(),
            session.child.stdout.as_ref().unwrap().as_raw_fd(),
            session.child.stderr.as_ref().unwrap().as_raw_fd(),
        ] {
            // SAFETY: all three pipe descriptors are owned by the live Child above.
            let changed = unsafe { libc::fcntl(fd, libc::F_SETFL, libc::O_NONBLOCK) };
            if changed == -1 {
                return Err(Failure::error(CONNECTION_ERROR));
            }
        }
        Ok(session)
    }

    pub fn disconnected(&mut self) -> bool {
        !matches!(self.child.try_wait(), Ok(None))
    }

    // The same deadline covers upload and reply. Continuously drain diagnostics
    // to keep a verbose SSH process from blocking on its own stderr pipe.
    fn exchange(
        &mut self,
        segments: &[&[u8]],
        timeout: Duration,
        failed: Failure,
    ) -> Result<String, Failure> {
        let mut pending = segments.iter().copied();
        let mut outgoing = pending.next().unwrap_or_default();
        let input = self.child.stdin.as_mut().unwrap();
        let output = self.child.stdout.as_mut().unwrap();
        let errors = self.child.stderr.as_mut().unwrap();
        let mut pipes = [
            libc::pollfd {
                fd: errors.as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            },
            libc::pollfd {
                fd: output.as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            },
            libc::pollfd {
                fd: input.as_raw_fd(),
                events: libc::POLLOUT,
                revents: 0,
            },
        ];
        let deadline = Instant::now() + timeout;
        let mut reply = Vec::new();
        let mut buffer = [0; 8192];
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err(failed);
            }
            let wait = remaining.min(CANCEL_INTERVAL);
            let count = if outgoing.is_empty() { 2 } else { 3 };
            // SAFETY: poll writes revents for only the first count elements of pipes.
            let ready =
                unsafe { libc::poll(pipes.as_mut_ptr(), count, wait.as_millis().max(1) as i32) };
            if ready < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            if ready < 0 {
                return Err(failed);
            }
            let _permission = self.commands.permission(&self.id, &self.alias)?;
            if ready == 0 {
                continue;
            }
            if pipes[0].revents != 0 {
                match errors.read(&mut buffer) {
                    Ok(0) => pipes[0].fd = -1,
                    Ok(size) => {
                        if let Some(log) = &mut self.diagnostics {
                            if log.len() + size > MAX_REPLY {
                                return Err(failed);
                            }
                            log.extend_from_slice(&buffer[..size]);
                        }
                        continue;
                    }
                    Err(error) if error.kind() == io::ErrorKind::WouldBlock => {}
                    Err(_) => return Err(failed),
                }
            }
            if !outgoing.is_empty() && pipes[2].revents != 0 {
                match input.write(outgoing) {
                    Ok(0) => return Err(failed),
                    Ok(written) if written == outgoing.len() => {
                        outgoing = pending.next().unwrap_or_default();
                    }
                    Ok(written) => outgoing = &outgoing[written..],
                    Err(error) if error.kind() == io::ErrorKind::WouldBlock => {}
                    Err(_) => return Err(failed),
                }
            }
            if pipes[1].revents == 0 {
                continue;
            }
            let size = match output.read(&mut buffer) {
                Ok(0) => return Err(failed),
                Ok(size) => size,
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => continue,
                Err(_) => return Err(failed),
            };
            if !outgoing.is_empty() || reply.len() + size > MAX_REPLY {
                return Err(Failure::error(PROTOCOL_ERROR));
            }
            reply.extend_from_slice(&buffer[..size]);
            if let Some(end) = memchr::memchr(b'\n', &buffer[..size]) {
                if end + 1 != size {
                    return Err(Failure::error(PROTOCOL_ERROR));
                }
                reply.pop();
                return String::from_utf8(reply).map_err(|_| Failure::error(PROTOCOL_ERROR));
            }
        }
    }

    fn fingerprint(&mut self) -> Result<String, Failure> {
        let ambiguous = Failure::error("无法唯一核验 SSH 主机密钥，请检查跳板机和代理日志设置。");
        let diagnostics = self.diagnostics.take().unwrap();
        let log = String::from_utf8_lossy(&diagnostics);
        let mut keys = log.lines().filter_map(|line| {
            let fields = line.strip_prefix("debug1: Server host key: ")?;
            fields
                .split_whitespace()
                .nth(1)
                .filter(|key| key.starts_with("SHA256:") && key.len() > 7)
        });
        let first = keys.next().ok_or(ambiguous)?;
        if keys.any(|key| key != first) {
            return Err(ambiguous);
        }
        Ok(first.to_owned())
    }

    pub fn open(
        &mut self,
        resources: &Path,
        operation: Operation<'_>,
    ) -> Result<Option<Grant>, Failure> {
        let start = Instant::now();
        let hello = self
            .exchange(&[], COMMAND_TIMEOUT, Failure::error(CONNECTION_ERROR))
            .map_err(|error| {
                connection_failure(
                    self.diagnostics.as_deref().unwrap_or_default(),
                    start.elapsed(),
                    error,
                )
            })?;
        let fields: Vec<_> = hello.split_whitespace().collect();
        let ["PULSE/1", "Linux", architecture, login] = fields.as_slice() else {
            return Err(Failure::error(
                "需要 Linux 主机和无额外输出的 SSH 命令环境。",
            ));
        };
        let fingerprint = self.fingerprint()?;
        let auto_update = match operation {
            Operation::Authorize { auto_update } => auto_update,
            Operation::Resume(grant) | Operation::Test(grant) | Operation::Uninstall(grant) => {
                if grant.fingerprint != fingerprint || grant.login != *login {
                    return Err(Failure {
                        status: Status::Changed,
                        message: "SSH 主机密钥或登录用户已改变，请核实后重新授权。",
                    });
                }
                grant.auto_update
            }
        };
        if matches!(operation, Operation::Test(_)) {
            // Close the test session before any remote file inspection or deployment.
            return Ok(None);
        }
        let reply = self.exchange(
            &[b"inspect\n"],
            COMMAND_TIMEOUT,
            Failure::error("无法检查远程组件，请检查文件权限及 sha256sum。"),
        )?;
        let installed = reply
            .strip_prefix("PULSE/1 ")
            .filter(|value| *value == "missing" || valid_digest(value))
            .ok_or(Failure::error("远程组件状态无效。"))?;
        if let Operation::Uninstall(grant) = operation {
            let request = format!("remove {}\n", grant.digest);
            let removed = self.exchange(
                &[request.as_bytes()],
                COMMAND_TIMEOUT,
                Failure::error("未能卸载，远端文件可能已改变。"),
            )?;
            if removed != "PULSE/1 removed" {
                return Err(Failure::error("无法确认卸载结果。"));
            }
            return Ok(None);
        }
        if !matches!(*architecture, "x86_64" | "aarch64") {
            return Err(Failure::error("仅支持 Linux x86_64 和 ARM64 主机。"));
        }
        let package = resources.join("remote");
        let bytes =
            fs::read(package.join("manifest.json")).map_err(|_| Failure::error(PACKAGE_ERROR))?;
        let manifest: Value =
            serde_json::from_slice(&bytes).map_err(|_| Failure::error(PACKAGE_ERROR))?;
        let digest = manifest["sha256"][*architecture]
            .as_str()
            .filter(|value| valid_digest(value))
            .ok_or(Failure::error(PACKAGE_ERROR))?;
        let start_error =
            Failure::error("无法启动统计组件，请检查远程目录写入权限、执行权限和网络。");
        let ready = if installed == digest {
            let request = format!("start {digest}\n");
            self.exchange(&[request.as_bytes()], COMMAND_TIMEOUT, start_error)?
        } else {
            if matches!(operation, Operation::Resume(_)) && !auto_update {
                return Err(Failure {
                    status: Status::Deployment,
                    message: "自动更新已关闭，请重新部署与当前版本匹配的统计组件。",
                });
            }
            let path = package.join(format!("linux-{architecture}/pulse-core"));
            let binary = fs::read(path).map_err(|_| Failure::error(PACKAGE_ERROR))?;
            if format!("{:x}", Sha256::digest(&binary)) != digest {
                return Err(Failure::error(
                    "内置的 Linux 组件校验失败，请重新安装 Codex Pulse。",
                ));
            }
            let header = format!("install {digest} {}\n", binary.len());
            self.exchange(&[header.as_bytes(), &binary], UPLOAD_TIMEOUT, start_error)?
        };
        if ready != "PULSE/1 ready" {
            return Err(Failure::error("远程组件版本不兼容。"));
        }
        self.last_used = Instant::now();
        Ok(Some(Grant {
            id: self.id.clone(),
            alias: self.alias.clone(),
            login: (*login).to_owned(),
            fingerprint,
            digest: digest.to_owned(),
            auto_update,
            disabled: false,
            last_connected_at: Some(chrono::Utc::now().timestamp()),
        }))
    }

    pub fn query(&mut self, request: &Value) -> Result<Value, Failure> {
        let line = format!("{request}\n");
        let reply = self.exchange(
            &[line.as_bytes()],
            COMMAND_TIMEOUT,
            Failure::offline("远程统计超时或连接中断。"),
        )?;
        let data: Value =
            serde_json::from_str(&reply).map_err(|_| Failure::error(PROTOCOL_ERROR))?;
        if !data.is_object() || !(data["error"].is_null() || data["error"].is_string()) {
            return Err(Failure::error(PROTOCOL_ERROR));
        }
        self.last_used = Instant::now();
        if let Some(error) = data["error"].as_str() {
            return Ok(json!({"error": error}));
        }
        if request["metrics"] == true && data["selected"] != request["thread"] {
            return Err(Failure::error("远端返回了其他会话的数据。"));
        }
        Ok(data)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn distinguish_unreachable_hosts_from_identity_changes() {
        let fallback = Failure::error(CONNECTION_ERROR);
        let dns = connection_failure(
            b"ssh: Could not resolve hostname example.invalid",
            Duration::ZERO,
            fallback,
        );
        assert_eq!(dns.status, Status::Offline);
        assert!(dns.message.contains("解析"));
        let timeout = connection_failure(b"", COMMAND_TIMEOUT, fallback);
        assert_eq!(timeout.status, Status::Offline);
        assert!(timeout.message.contains("超时"));
        let untrusted =
            connection_failure(b"Host key verification failed.", Duration::ZERO, fallback);
        assert_eq!(untrusted.status, Status::Changed);
        let unknown =
            connection_failure(b"ssh: Bad configuration option", Duration::ZERO, fallback);
        assert_eq!(unknown.status, Status::Error);
    }

    #[test]
    fn blocked_binary_upload_expires_before_the_process_exits() {
        let mut sleeping = Command::new("/bin/sleep");
        sleeping.arg("5");
        let mut session =
            Session::spawn(sleeping, NativeCommands::default(), "test", "lab").unwrap();
        let binary = vec![0; 1024 * 1024];
        let result = session.exchange(
            &[&binary],
            Duration::from_millis(50),
            Failure::error("timeout"),
        );
        assert_eq!(result.unwrap_err().message, "timeout");
        assert!(!session.disconnected());
    }

    #[test]
    fn uninstall_interrupts_an_upload_blocked_on_stdin() {
        let mut sleeping = Command::new("/bin/sleep");
        sleeping.arg("5");
        let commands = NativeCommands::default();
        let mut session = Session::spawn(sleeping, commands.clone(), "ssh:lab", "lab").unwrap();
        let binary = vec![0; 1024 * 1024];
        let cancellation = std::thread::spawn(move || {
            std::thread::sleep(CANCEL_INTERVAL);
            commands.enqueue(json!({"action":"uninstall","hostId":"ssh:lab","alias":"lab"}));
        });
        let started = Instant::now();
        let result = session.exchange(&[&binary], UPLOAD_TIMEOUT, Failure::error("timeout"));
        cancellation.join().unwrap();
        assert!(result.unwrap_err().message.contains("撤销"));
        assert!(started.elapsed() < Duration::from_secs(1));
    }

    #[test]
    fn rejects_a_reply_for_another_conversation() {
        let mut echo = Session::spawn(
            Command::new("/bin/cat"),
            NativeCommands::default(),
            "test",
            "lab",
        )
        .unwrap();
        let result = echo.query(&json!({"metrics":true,"thread":"requested","selected":"other"}));
        assert_eq!(result.unwrap_err().message, "远端返回了其他会话的数据。");
    }
}
