import { Desktop } from './pipe.mjs'
import { install } from './integrate.mjs'

const desktop = new Desktop(process.env.CODEX_ELECTRON_USER_DATA_PATH)
desktop.on('error', error => {
  console.error(error.message)
  process.exitCode = 1
})
await install(desktop)
