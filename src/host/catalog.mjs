import {execFileSync} from 'node:child_process'
import {mkdirSync, readFileSync, renameSync, statSync, writeFileSync} from 'node:fs'
import {homedir} from 'node:os'
import {dirname, join} from 'node:path'

// Read only the two global settings. Account preferences and conversation text
// never need to enter the routing table.
const connectionsKey = 'codex-managed-remote-connections'
const membershipKey = 'thread-project-membership-host-ids'
const query = `SELECT key, value FROM settings WHERE scope='global'
  AND key IN ('${connectionsKey}', '${membershipKey}')`

export class Catalog {
  #database
  #stamp
  hosts = new Map()
  threads = new Map()

  constructor(home = homedir()) {
    this.#database = join(home, '.codex/.codex-global-state.sqlite')
  }

  reload() {
    const stat = statSync(this.#database, {throwIfNoEntry: false, bigint: true})
    const wal = statSync(this.#database + '-wal', {throwIfNoEntry: false, bigint: true})
    const stamp = [stat?.ino, stat?.mtimeNs, wal?.ino, wal?.mtimeNs].join('/')
    if (stamp === this.#stamp) return false
    const settings = new Map()
    if (stat) {
      const rows = execFileSync('/usr/bin/sqlite3', [
        '-init', '/dev/null', '-readonly', '-batch', '-json', this.#database, query
      ], {encoding: 'utf8', timeout: 1500, stdio: ['ignore', 'pipe', 'pipe']})
      for (const row of JSON.parse(rows || '[]')) settings.set(row.key, JSON.parse(row.value))
    }
    const hosts = new Map()
    for (const {hostId, alias} of settings.get(connectionsKey) ?? []) {
      if (typeof hostId !== 'string' || !hostId || hostId === 'local') continue
      if (typeof alias !== 'string' || !/^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$/.test(alias)) continue
      hosts.set(hostId, alias)
    }
    this.hosts = hosts
    this.threads = new Map(Object.entries(settings.get(membershipKey) ?? {}))
    this.#stamp = stamp
    return true
  }
}

export class Grants {
  #file
  #values

  constructor(home = homedir()) {
    this.#file = join(home, 'Library/Application Support/io.github.ygzhu.codex-pulse/remote-grants.json')
    try {
      const records = JSON.parse(readFileSync(this.#file, 'utf8'))
      this.#values = new Map(records.map(record => [record.id, record]))
    } catch (error) {
      if (error.code !== 'ENOENT') throw error
      this.#values = new Map()
    }
  }

  get(id) {
    return this.#values.get(id)
  }

  entries() {
    return this.#values.entries()
  }

  save(id, value) {
    const next = new Map(this.#values)
    if (value) next.set(id, {...value, id})
    else next.delete(id)
    mkdirSync(dirname(this.#file), {recursive: true, mode: 0o700})
    const temporary = this.#file + '.' + process.pid + '.tmp'
    writeFileSync(temporary, JSON.stringify([...next.values()]), {mode: 0o600})
    renameSync(temporary, this.#file)
    this.#values = next
  }
}
