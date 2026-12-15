import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { PassThrough } from 'node:stream'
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
  const threads = []
  desktop.on('state', (state, thread) => {
    states.push(state)
    threads.push(thread)
  })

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
    const thread = '00000000-0000-4000-8000-000000000001'
    report('first', first, {state: 'connected', focused: true, thread})
    const second = await openWindow('second')
    report('second', second, {state: 'reading', focused: true, thread})
    report('first', first, {state: 'connected', focused: false})
    assert.deepEqual(states, ['connected', 'reading'])
    assert.deepEqual(threads, [thread, undefined])

    desktop.emit('Page.frameNavigated', {frame: {url, loaderId: 'reload'}}, 'second')
    await new Promise(resolve => setImmediate(resolve))
    report('second', second, {state: 'connected', focused: true})
    assert.equal(states.at(-1), 'waiting')
    report('second', context, {state: 'unavailable', focused: true})
    assert.equal(states.at(-1), 'unavailable')
    report('second', context, {state: 'connected', focused: true, thread: 'private text'})
    assert.equal(threads.at(-1), undefined)
    desktop.emit('Target.detachedFromTarget', {sessionId: 'second'})
    report('second', context, {state: 'connected', focused: true})
    assert.equal(states.at(-1), 'waiting')
  } finally {
    desktop.emit('disconnect')
  }
})

test('settings apply to new, mounted and reloaded pages without keeping the host alive', async () => {
  const desktop = new EventEmitter()
  const input = new PassThrough()
  const url = 'app://-/index.html'
  const session = 'test-window'
  const initial = {context: false, session: true, quota: true, theme: 'system', refreshSeconds: 15}
  const changed = {...initial, quota: false, theme: 'dark', refreshSeconds: 30}
  const updates = []
  let context = 0
  desktop.send = async (method, params) => {
    if (method === 'Target.attachToTarget') return {sessionId: session}
    if (method === 'Page.getFrameTree') return {frameTree: {frame: {url, loaderId: 'initial'}}}
    if (method === 'Page.createIsolatedWorld') return {executionContextId: ++context}
    if (method === 'Runtime.callFunctionOn') {
      updates.push({context: params.executionContextId, preferences: params.arguments.at(-1).value})
    }
    return {}
  }
  try {
    await install(desktop, input)
    input.write(JSON.stringify(initial) + '\n')
    desktop.emit('Target.targetCreated', {targetInfo: {type: 'page', url, targetId: 'chat'}})
    await new Promise(resolve => setImmediate(resolve))
    input.write(JSON.stringify(changed) + '\n')
    desktop.emit('Page.frameNavigated', {frame: {url, loaderId: 'reload'}}, session)
    await new Promise(resolve => setImmediate(resolve))
    assert.deepEqual(updates, [
      {context: 1, preferences: initial},
      {context: 1, preferences: changed},
      {context: 2, preferences: changed}
    ])
  } finally {
    desktop.emit('disconnect')
  }
  assert.ok(input.destroyed)
})
