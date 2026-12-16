import {Catalog, Grants} from './catalog.mjs'
import {RemoteError, SSHSession} from './ssh.mjs'

const idleDelay = 5 * 60_000
const unavailable = '无法读取远程机器配置，请检查 Codex 本地索引。'

function problem(error) {
  return error instanceof RemoteError ? error.message : '无法处理远程统计，请检查组件和本地授权文件。'
}

class Machine {
  constructor(id, alias, manager) {
    this.id = id
    this.alias = alias
    this.manager = manager
    this.grant = manager.grants.get(id)
    this.status = this.grant ? 'idle' : 'denied'
    if (this.grant && this.grant.alias !== alias) {
      this.status = 'changed'
      this.message = 'SSH 别名已改变，请重新授权。'
    }
  }

  describe() {
    return {
      id: this.id, alias: this.alias, status: this.status, message: this.message,
      removed: this.removed,
      authorized: !!this.grant, autoUpdate: this.grant?.autoUpdate ?? true
    }
  }

  update(status, message) {
    this.status = status
    this.message = message
    this.manager.publish()
  }

  disconnect() {
    clearTimeout(this.timer)
    const session = this.session
    this.session = null
    this.connecting = null
    session?.close()
  }

  resetTimer() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => {
      this.disconnect()
      this.update('idle')
    }, idleDelay)
    this.timer.unref()
  }

  save(grant) {
    this.manager.grants.save(this.id, grant)
    this.grant = grant
  }

  fail(error) {
    this.disconnect()
    this.update(error.status ?? 'error', problem(error))
  }

  async connect(options) {
    this.disconnect()
    this.update('busy', options.uninstall ? '正在卸载…' : '正在检查 SSH 连接和远程组件…')
    const session = this.manager.start(this.alias, () => {
      if (session !== this.session || this.status !== 'ready') return
      this.fail(new RemoteError('SSH 连接已断开，请重试。'))
      this.manager.invalidate(this.id)
    })
    this.session = session
    try {
      const identity = await session.open(options)
      if (session !== this.session) return
      if (options.uninstall) {
        this.disconnect()
        this.update('denied')
        return
      }
      if (!options.grant || identity.digest !== options.grant.digest) {
        this.save({...identity, alias: this.alias})
      }
      this.resetTimer()
      this.update('ready')
    } catch (error) {
      if (session === this.session) this.fail(error)
    }
  }

  async command({action, autoUpdate}) {
    try {
      if (action === 'revoke' || action === 'uninstall') {
        const grant = this.grant
        this.disconnect()
        this.save(null)
        this.update('denied')
        if (action === 'uninstall' && grant?.alias === this.alias) {
          await this.connect({grant, uninstall: true})
        }
      } else if (action === 'authorize' && this.status !== 'busy') {
        await this.connect({autoUpdate: autoUpdate === true})
      } else if (action === 'autoUpdate' && this.grant && this.status !== 'busy') {
        this.save({...this.grant, autoUpdate: autoUpdate === true})
        this.manager.publish()
      }
    } catch (error) {
      this.fail(error)
    }
  }

  async query(request, retry) {
    if (this.status === 'idle' || (this.status === 'error' && this.grant && retry)) {
      this.connecting = this.connect({grant: this.grant, autoUpdate: this.grant.autoUpdate})
    }
    if (this.connecting) await this.connecting
    if (this.status !== 'ready' || !this.grant) {
      return {error: this.message ?? '此机器尚未授权。'}
    }
    const session = this.session
    this.resetTimer()
    try {
      const data = await session.query(request)
      if (session !== this.session) return {error: '远程连接已变更。'}
      if (!request.history && !data.error && data.selected !== request.thread) {
        throw new RemoteError('远端返回了其他会话的数据。')
      }
      return data
    } catch (error) {
      if (session === this.session) this.fail(error)
      return {error: problem(error)}
    }
  }
}

export class RemoteHosts {
  #machines = new Map()
  #catalog
  #emit

  constructor({emit, invalidate, home, start = (alias, onExit) => new SSHSession(alias, onExit)}) {
    this.#emit = emit
    this.invalidate = invalidate
    this.start = start
    this.#catalog = new Catalog(home)
    this.home = home
  }

  publish() {
    const machines = Array.from(this.#machines.values(), machine => machine.describe())
    this.#emit({event: 'machines', machines})
  }

  reload() {
    const changedCatalog = this.#catalog.reload()
    if (!changedCatalog && this.grants) return
    this.grants ??= new Grants(this.home)
    const next = new Map()
    for (const [id, alias] of this.#catalog.hosts) {
      const prior = this.#machines.get(id)
      next.set(id, !prior?.removed && prior?.alias === alias ? prior : new Machine(id, alias, this))
    }
    for (const [id, machine] of this.#machines) {
      if (next.get(id) !== machine) machine.disconnect()
    }
    // Keep removed hosts visible for local revocation only. Never SSH to a
    // destination based solely on an old grant.
    for (const [id, grant] of this.grants.entries()) {
      if (next.has(id)) continue
      const orphan = new Machine(id, grant.alias, this)
      orphan.removed = true
      orphan.status = 'changed'
      orphan.message = 'Codex 已移除此机器，请撤销本机授权。'
      next.set(id, orphan)
    }
    const changed = next.size !== this.#machines.size ||
      [...next].some(([id, machine]) => machine !== this.#machines.get(id))
    this.#machines = next
    if (changed) this.publish()
  }

  hostId(thread) {
    const id = this.#catalog.threads.get(thread)
    return id === 'local' ? undefined : id
  }

  async snapshot(thread, {details, speedDetails, action}, local) {
    try {
      this.reload()
    } catch {
      // The local reader looks up the exact UUID. Never send a known remote
      // thread there, including when its current mapping cannot be refreshed.
      if (!this.hostId(thread)) return local()
      return {error: unavailable}
    }
    const id = this.hostId(thread)
    if (!id) return local()
    try {
      const machine = this.#machines.get(id)
      if (!machine || !this.#catalog.hosts.has(id)) return {error: '请检查 Codex 中的 SSH 连接配置。'}
      if (action === 'requestAuthorization') {
        this.publish()
        this.#emit({event: 'requestAuthorization', hostId: id})
      } else {
        const data = await machine.query({metrics: true, thread, details, speedDetails}, action === 'retry')
        this.reload()
        if (machine !== this.#machines.get(this.hostId(thread))) return {error: '会话所属机器已改变，请刷新。'}
        return {...data, remote: machine.describe()}
      }
      return {error: '请在 Mac 上确认授权。', remote: machine.describe()}
    } catch (error) {
      return {error: error instanceof RemoteError ? error.message : unavailable}
    }
  }

  // Only the native app's stdin pipe can change grants. The composer binding
  // may request a native prompt, but cannot choose the destination or approve.
  async command(command) {
    const {action, hostId, alias, request, days, thread} = command
    try {
      // Revocation requires only the recorded grant. It must still work if
      // Codex removed the host or its settings database is unavailable.
      if (action === 'revoke') {
        const known = this.#machines.get(hostId)
        if (!known || known.alias !== alias) return this.publish()
        await known.command(command)
        if (known.removed && !known.grant) this.#machines.delete(hostId)
        this.publish()
        this.invalidate(hostId)
        return
      }
      this.reload()
      if (action === 'machines') return this.publish()
      const machine = this.#machines.get(hostId)
      const configured = this.#catalog.hosts.has(hostId)
      if (action === 'history') {
        if (!configured || (thread && this.hostId(thread) !== hostId)) {
          throw new RemoteError('会话来源已改变，请重新选择统计来源。')
        }
        const result = await machine.query({history: true, days, thread}, command.retry === true)
        this.reload()
        if (machine !== this.#machines.get(hostId) || (thread && this.hostId(thread) !== hostId)) {
          throw new RemoteError('远程机器已变更。')
        }
        if (result.error) throw new RemoteError(result.error)
        this.#emit({event: 'history', request, snapshot: result})
        return
      }
      if (!machine || machine.alias !== alias) return this.publish()
      if (!configured) return this.publish()
      if (action === 'autoUpdate') return machine.command(command)
      if (action !== 'authorize' && action !== 'uninstall') return
      const change = machine.command(command)
      this.invalidate(hostId)
      await change
      this.invalidate(hostId)
    } catch (error) {
      if (action === 'history') this.#emit({event: 'history', request, error: problem(error)})
      else this.publishSavedGrants()
    }
  }

  publishSavedGrants() {
    try {
      this.grants ??= new Grants(this.home)
    } catch {
      this.#emit({event: 'machines', machines: [], error: '无法读取本机保存的远程授权。'})
      return
    }
    for (const [id, grant] of this.grants.entries()) {
      if (this.#machines.has(id)) continue
      const machine = new Machine(id, grant.alias, this)
      machine.removed = true
      machine.status = 'changed'
      this.#machines.set(id, machine)
    }
    this.#emit({event: 'machines', machines: Array.from(this.#machines.values(), machine => machine.describe()), error: unavailable})
  }

  close() {
    for (const machine of this.#machines.values()) machine.disconnect()
  }
}
