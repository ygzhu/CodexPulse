import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { test } from 'node:test'
import { install } from '../.build/Codex PowerTools.app/Contents/Resources/host/integrate.mjs'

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
