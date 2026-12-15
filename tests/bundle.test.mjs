import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { test } from 'node:test'
import { install } from '../.build/Codex Pulse.app/Contents/Resources/host/integrate.mjs'

test('packaged host loads composer resources without requiring a running client', async () => {
  const desktop = new EventEmitter()
  const commands = []
  desktop.send = async method => commands.push(method)
  try {
    await install(desktop)
    assert.deepEqual(commands, ['Target.setDiscoverTargets'])
  } finally {
    desktop.emit('disconnect')
  }
})

test('menu state follows the focused window and ignores old documents after reload', async () => {
  const desktop = new EventEmitter()
  const states = []
  desktop.on('state', state => states.push(state))

  const url = 'app://-/index.html'
  let context = 0
  desktop.send = async (method, params) => {
    if (method === 'Target.attachToTarget') return {sessionId: params.targetId}
    if (method === 'Page.getFrameTree') return {frameTree: {frame: {url, loaderId: 'initial'}}}
    if (method === 'Page.createIsolatedWorld') return {executionContextId: ++context}
    return {}
  }

  async function openWindow(targetId) {
    desktop.emit('Target.targetCreated', {targetInfo: {targetId, type: 'page', url}})
    await new Promise(resolve => setImmediate(resolve))
    return context
  }

  function report(session, executionContextId, status) {
    desktop.emit('Runtime.bindingCalled', {
      name: 'reportMeterStatus', executionContextId, payload: JSON.stringify(status)
    }, session)
  }

  try {
    await install(desktop)
    const first = await openWindow('first')
    report('first', first, {state: 'connected', focused: true})
    const second = await openWindow('second')
    report('second', second, {state: 'reading', focused: true})
    report('first', first, {state: 'connected', focused: false})
    assert.deepEqual(states, ['connected', 'reading'])

    desktop.emit('Page.frameNavigated', {frame: {url, loaderId: 'reload'}}, 'second')
    await new Promise(resolve => setImmediate(resolve))
    report('second', second, {state: 'connected', focused: true})
    assert.equal(states.at(-1), 'waiting')
    report('second', context, {state: 'unavailable', focused: true})
    assert.equal(states.at(-1), 'unavailable')
    desktop.emit('Target.detachedFromTarget', {sessionId: 'second'})
    report('second', context, {state: 'connected', focused: true})
    assert.equal(states.at(-1), 'waiting')
  } finally {
    desktop.emit('disconnect')
  }
})
