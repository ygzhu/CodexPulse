// The Python test supplies an isolated HOME with a synthetic thread.
import assert from 'node:assert/strict'
import { pathToFileURL } from 'node:url'

const [hostModule, thread] = process.argv.slice(2)
const { startReader } = await import(pathToFileURL(hostModule))
const reader = startReader()
try {
  const snapshot = await reader.read(thread)
  assert.deepEqual(snapshot.categories, {})
  assert.deepEqual(snapshot.breakdown, {})
  const detailed = await reader.read(thread, {details: true})
  assert.equal(detailed.used, snapshot.used)
  assert.equal(detailed.categories.messages, 0)
  assert.deepEqual(detailed.breakdown.messages, {})
  console.log(JSON.stringify(snapshot))
} finally {
  reader.close()
}
