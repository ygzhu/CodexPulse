import { Desktop } from './pipe.mjs'
import { install } from './integrate.mjs'

// Losing the menu bar must not tear down ChatGPT's debugging pipe.
process.stdout.on('error', error => {
  if (error.code !== 'EPIPE') console.error(error.message)
})

function send(message) {
  if (!process.stdout.destroyed) process.stdout.write(JSON.stringify(message) + '\n')
}

function reportState(state, thread, hostId) {
  const message = {state, hostId}
  if (state === 'started') message.pid = desktop.app.pid
  if (state === 'connected') message.thread = thread
  send(message)
}

function failed(error) {
  console.error(error.message)
  desktop.emit('state', 'failed')
  process.exitCode = 1
}

const desktop = new Desktop(process.env.CODEX_ELECTRON_USER_DATA_PATH)
desktop.on('error', failed)
desktop.on('state', reportState)
desktop.on('remote', send)
desktop.once('disconnect', () => {
  desktop.off('state', reportState)
  reportState('disconnected')
})
if (desktop.app.pid) {
  reportState('started')
  await install(desktop, process.stdin).catch(failed)
}
