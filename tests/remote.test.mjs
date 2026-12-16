import assert from 'node:assert/strict'
import {execFileSync, spawn} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {test} from 'node:test'
import {fileURLToPath} from 'node:url'
import {RemoteHosts} from '../.build/Codex Pulse.app/Contents/Resources/host/remote.mjs'
import {SSHSession} from '../.build/Codex Pulse.app/Contents/Resources/host/ssh.mjs'

const resources = fileURLToPath(new URL('../.build/Codex Pulse.app/Contents/Resources/', import.meta.url))
const fixture = fileURLToPath(new URL('remote-shell.sh', import.meta.url))
const executable = join(resources, 'bin/pulse-core')
const digest = createHash('sha256').update(readFileSync(executable)).digest('hex')
const target = {hostId: 'ssh:lab', alias: 'lab'}
const other = {hostId: 'ssh:other', alias: 'other'}
const thread = '00000000-0000-4000-8000-000000000001'
const otherThread = '00000000-0000-4000-8000-000000000002'

function environment(t) {
  const home = mkdtempSync(join(tmpdir(), 'pulse test-'))
  const guest = join(home, 'guest')
  const installed = join(guest, '.local/share/codex-pulse/bin/pulse-core')
  const database = join(home, '.codex/.codex-global-state.sqlite')
  mkdirSync(join(home, '.codex'))
  mkdirSync(guest)
  writeFileSync(join(home, 'settings.json'), JSON.stringify({
    'codex-managed-remote-connections': [target, other],
    'thread-project-membership-host-ids': {[thread]: target.hostId, [otherThread]: other.hostId}
  }))
  execFileSync('/usr/bin/sqlite3', [database], {
    cwd: home,
    input: `
      CREATE TABLE settings(scope, key PRIMARY KEY, value);
      INSERT INTO settings SELECT 'global', key, value
        FROM json_each(CAST(readfile('settings.json') AS TEXT));
    `
  })
  const events = []
  const connections = []
  const server = {key: 'fixture'}
  function start(alias, onExit) {
    connections.push(alias)
    return new SSHSession(alias, onExit, {
      connect() {
        return spawn('/bin/sh', [fixture, join(resources, 'host/remote.sh')], {
          env: {HOME: guest, PATH: '/bin:/usr/bin:/sbin', TEST_HOST_KEY: server.key}
        })
      },
      bundle: () => ({digest, executable})
    })
  }
  function open() {
    const hosts = new RemoteHosts({home, start, emit: event => events.push(event), invalidate() {}})
    t.after(() => hosts.close())
    return hosts
  }
  t.after(() => rmSync(home, {recursive: true, force: true}))
  return {open, events, connections, installed, server, database, home}
}

test('only native confirmation for the matching machine can install or revoke', async t => {
  const {open, events, connections, installed} = environment(t)
  const hosts = open()
  const denied = await hosts.snapshot(thread, {action: 'authorize', hostId: other.hostId})
  assert.equal(denied.remote.status, 'denied')
  await hosts.snapshot(thread, {action: 'requestAuthorization', hostId: other.hostId})
  assert.deepEqual(events.at(-1), {event: 'requestAuthorization', hostId: target.hostId})
  await hosts.command({action: 'authorize', ...target, alias: other.alias})
  assert.deepEqual(connections, [])
  await hosts.command({action: 'authorize', ...target, autoUpdate: true})
  assert.deepEqual(connections, ['lab'])
  assert.equal((await hosts.snapshot(thread, {})).remote.status, 'ready')
  assert.equal((await hosts.snapshot(otherThread, {})).remote.status, 'denied')
  assert.equal(existsSync(installed), true)
  await hosts.command({action: 'history', request: 'wrong-source', ...target, thread: otherThread, days: 1})
  assert.match(events.at(-1).error, /来源/)
  await hosts.command({action: 'revoke', ...target})
  assert.equal(existsSync(installed), true)
  assert.equal((await open().snapshot(thread, {})).remote.status, 'denied')
  assert.deepEqual(connections, ['lab'])
})

test('reconnect checks identity, respects manual updates and uninstalls only the authorized binary', async t => {
  const {open, server, installed, events} = environment(t)
  const hosts = open()
  await hosts.command({action: 'authorize', ...target, autoUpdate: true})
  await hosts.command({action: 'autoUpdate', ...target, autoUpdate: false})
  hosts.close()
  writeFileSync(installed, 'outdated')
  const manual = open()
  assert.equal((await manual.snapshot(thread, {})).remote.status, 'changed')
  assert.equal(readFileSync(installed, 'utf8'), 'outdated')
  await manual.command({action: 'authorize', ...target, autoUpdate: true})
  assert.deepEqual(readFileSync(installed), readFileSync(executable))
  manual.close()
  server.key = 'replacement'
  writeFileSync(installed, 'outdated')
  assert.equal((await open().snapshot(thread, {})).remote.status, 'changed')
  assert.equal(readFileSync(installed, 'utf8'), 'outdated')
  server.key = 'fixture'
  const restored = open()
  assert.equal((await restored.snapshot(thread, {})).remote.status, 'ready')
  assert.deepEqual(readFileSync(installed), readFileSync(executable))
  await restored.command({action: 'uninstall', ...target})
  assert.equal(existsSync(installed), false)
  assert.equal(events.at(-1).machines.find(machine => machine.id === target.hostId).authorized, false)
})

test('ambiguous server keys cannot authorize the destination behind a jump host', async t => {
  const {open, server, installed, events} = environment(t)
  server.key = 'jump\ndebug1: Server host key: ssh-ed25519 SHA256:destination'
  const hosts = open()
  await hosts.command({action: 'authorize', ...target, autoUpdate: true})
  assert.equal(events.at(-1).machines[0].authorized, false)
  assert.equal(existsSync(installed), false)
})

test('a broken catalog cannot block local reads or revocation, or reroute a known remote', async t => {
  const {open, database, connections, events} = environment(t)
  const hosts = open()
  await hosts.command({action: 'authorize', ...target, autoUpdate: true})
  execFileSync('/usr/bin/sqlite3', [database, 'DROP TABLE settings'])
  const local = () => ({used: 12000})
  assert.equal((await hosts.snapshot('local-thread', {}, local)).used, 12000)
  assert.ok((await hosts.snapshot(thread, {}, local)).error)
  await hosts.command({action: 'revoke', ...target})
  assert.equal(connections.length, 1)
  const fresh = open()
  await fresh.command({action: 'machines'})
  assert.deepEqual(events.at(-1).machines, [])
})

test('a damaged grants file does not prevent local statistics', async t => {
  const {open, home, connections} = environment(t)
  const settings = join(home, 'Library/Application Support/io.github.ygzhu.codex-pulse')
  mkdirSync(settings, {recursive: true})
  writeFileSync(join(settings, 'remote-grants.json'), '{')
  const hosts = open()
  const local = () => ({used: 12000})
  assert.equal((await hosts.snapshot('local-thread', {}, local)).used, 12000)
  assert.ok((await hosts.snapshot(thread, {}, local)).error)
  assert.deepEqual(connections, [])
})
