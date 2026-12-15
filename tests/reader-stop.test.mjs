import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { EventEmitter, once } from 'node:events'
import { test } from 'node:test'
import { install } from '../.build/Codex Pulse.app/Contents/Resources/host/integrate.mjs'

test('a stopped statistics worker requires a restart, even after focus changes', async () => {
  const desktop = new EventEmitter()
  const states = []
  desktop.on('state', state => states.push(state))
  const url = 'app://-/index.html'
  const session = 'active'
  const executionContextId = 1
  desktop.send = async method => {
    if (method === 'Target.attachToTarget') return {sessionId: session}
    if (method === 'Page.getFrameTree') return {frameTree: {frame: {url, loaderId: 'initial'}}}
    if (method === 'Page.createIsolatedWorld') return {executionContextId}
    return {}
  }
  function report(state) {
    desktop.emit('Runtime.bindingCalled', {
      name: 'reportMeterStatus', executionContextId, payload: JSON.stringify({state, focused: true})
    }, session)
  }
  try {
    await install(desktop)
    desktop.emit('Target.targetCreated', {targetInfo: {type: 'page', url, targetId: 'chat'}})
    await new Promise(resolve => setImmediate(resolve))
    report('unavailable')
    assert.deepEqual(states, ['unavailable'])

    // Only the reader launched by this isolated test process may be stopped.
    const output = execFileSync('/usr/bin/pgrep', ['-P', String(process.pid), '-f', '/bin/pulse-core reader$'])
    const readerPID = Number(output.toString().trim())
    assert.ok(Number.isSafeInteger(readerPID) && readerPID > 1)
    const failure = once(desktop, 'state', {signal: AbortSignal.timeout(5000)})
    process.kill(readerPID, 'SIGTERM')
    assert.deepEqual(await failure, ['failed'])
    report('connected')
    desktop.emit('Target.detachedFromTarget', {sessionId: session})
    assert.equal(states.at(-1), 'failed')
  } finally {
    desktop.emit('disconnect')
  }
})
