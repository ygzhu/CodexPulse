// The Python test supplies an isolated HOME with a synthetic thread.
import { pathToFileURL } from 'node:url'

const [hostModule, thread] = process.argv.slice(2)
const { startReader } = await import(pathToFileURL(hostModule))
const reader = startReader()
try {
  const snapshot = await reader.read(thread)
  console.log(JSON.stringify(snapshot))
} finally {
  reader.close()
}
