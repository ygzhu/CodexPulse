import {spawn} from 'node:child_process'
import {createHash} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {createInterface} from 'node:readline'

const packageRoot = new URL('../remote/', import.meta.url)
const script = readFileSync(new URL('remote.sh', import.meta.url), 'utf8')
const remoteCommand = "exec sh -c '" + script.replaceAll("'", "'\\''") + "'"
const handshakeTimeout = 15_000
const uploadTimeout = 60_000
const queryTimeout = 15_000
const digestPattern = /^[0-9a-f]{64}$/

export class RemoteError extends Error {
  constructor(message, status = 'error') {
    super(message)
    this.status = status
  }
}

function connectSSH(alias) {
  return spawn('/usr/bin/ssh', [
    '-T', '-oLogLevel=DEBUG1', '-oBatchMode=yes', '-oStrictHostKeyChecking=yes', '-oUpdateHostKeys=no',
    '-oControlPath=none', '-oClearAllForwardings=yes', '-oForwardAgent=no',
    '-oForwardX11=no', '-oPermitLocalCommand=no', '-oConnectTimeout=10',
    '-oServerAliveInterval=15', '-oServerAliveCountMax=2', '-oFingerprintHash=sha256',
    '--', alias, remoteCommand
  ], {stdio: ['pipe', 'pipe', 'pipe']})
}

function readPackage(architecture) {
  if (!['x86_64', 'aarch64'].includes(architecture)) {
    throw new RemoteError('仅支持 Linux x86_64 和 ARM64 主机。')
  }
  const manifest = JSON.parse(readFileSync(new URL('manifest.json', packageRoot), 'utf8'))
  const digest = manifest.sha256[architecture]
  if (!digestPattern.test(digest)) throw new RemoteError('安装包缺少有效的远程组件校验值。')
  return {digest, executable: new URL(`linux-${architecture}/pulse-core`, packageRoot)}
}

// Each connection has its own SSH handshake. Never send a query or installer
// to a new login or server key on the strength of an earlier authorization.
export class SSHSession {
  #child
  #lines
  #fingerprints = new Set()
  #tail = Promise.resolve()

  constructor(alias, onExit, {connect = connectSSH, bundle = readPackage} = {}) {
    this.bundle = bundle
    this.#child = connect(alias)
    const diagnostics = createInterface({input: this.#child.stderr})
    diagnostics.on('line', line => {
      const server = /^debug1: Server host key: \S+ (SHA256:\S+)/.exec(line)
      if (server) this.#fingerprints.add(server[1])
    })
    this.#lines = createInterface({input: this.#child.stdout})[Symbol.asyncIterator]()
    this.#child.on('error', () => this.close())
    this.#child.stdin.on('error', () => this.close())
    this.#child.once('close', onExit)
  }

  async #receive(timeout, reason) {
    const timer = setTimeout(() => this.close(), timeout)
    try {
      const {value, done} = await this.#lines.next()
      if (done) throw new RemoteError(reason)
      return value
    } finally {
      clearTimeout(timer)
    }
  }

  #send(line) {
    this.#child.stdin.write(line + '\n')
  }

  async open({grant, autoUpdate, uninstall}) {
    const hello = await this.#receive(handshakeTimeout, 'SSH 连接失败，请先在终端检查主机密钥和免交互登录。')
    const match = /^PULSE\/1 Linux (\S+) (\S+)$/.exec(hello)
    if (!match) throw new RemoteError('需要 Linux 主机和无额外输出的 SSH 命令环境。')
    // A verbose jump host can also write SSH diagnostics to this stream.
    // A connection must identify one unambiguous server before we send data.
    if (this.#fingerprints.size !== 1) {
      throw new RemoteError('无法唯一核验 SSH 主机密钥，请检查跳板机和代理日志设置。')
    }
    const [, architecture, login] = match
    const [fingerprint] = this.#fingerprints
    if (grant && (grant.fingerprint !== fingerprint || grant.login !== login)) {
      throw new RemoteError('SSH 主机密钥或登录用户已改变，请核实后重新授权。', 'changed')
    }
    this.#send('inspect')
    const reply = await this.#receive(handshakeTimeout, '无法检查远程组件，请检查文件权限及 sha256sum。')
    const installed = /^PULSE\/1 (missing|[a-f0-9]{64})$/.exec(reply)?.[1]
    if (!installed) throw new RemoteError('远程组件状态无效。')
    if (uninstall) {
      this.#send('remove ' + grant.digest)
      const removed = await this.#receive(queryTimeout, '未能卸载，远端文件可能已改变。')
      if (removed !== 'PULSE/1 removed') throw new RemoteError('无法确认卸载结果。')
      return
    }

    const {digest, executable} = this.bundle(architecture)
    const installing = installed !== digest
    if (installing) {
      if (grant && !autoUpdate) {
        throw new RemoteError('需安装当前版本，自动更新已关闭，请再次授权。', 'changed')
      }
      const binary = readFileSync(executable)
      if (createHash('sha256').update(binary).digest('hex') !== digest) {
        throw new RemoteError('内置的 Linux 组件校验失败，请重新安装 Codex Pulse。')
      }
      this.#send(`install ${digest} ${binary.length}`)
      this.#child.stdin.write(binary)
    } else {
      this.#send('start ' + digest)
    }
    // Wait for the running reader before recording a successful deployment.
    const ready = await this.#receive(installing ? uploadTimeout : queryTimeout,
      '无法启动统计组件，请检查远程目录写入权限、执行权限和网络。')
    if (ready !== 'PULSE/1 ready') throw new RemoteError('远程组件版本不兼容。')
    return {login, fingerprint, digest, autoUpdate}
  }

  query(request) {
    // The CLI replies in order. A broken pipe invalidates all queued work.
    this.#tail = this.#tail.then(async () => {
      this.#send(JSON.stringify(request))
      const line = await this.#receive(queryTimeout, '远程统计超时或连接中断。')
      return JSON.parse(line)
    })
    return this.#tail
  }

  close() {
    this.#child.stdin.end()
    this.#child.kill()
  }
}
