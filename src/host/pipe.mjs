import { EventEmitter } from 'node:events'
import { spawn } from 'node:child_process'

export class Desktop extends EventEmitter {
  #sequence = 0
  #calls = new Map()

  constructor(profile) {
    super()
    const executable = '/Applications/ChatGPT.app/Contents/MacOS/ChatGPT'
    const args = ['--remote-debugging-pipe']
    const env = { ...process.env }
    if (profile) {
      args.push('--user-data-dir=' + profile)
      env.CODEX_ELECTRON_USER_DATA_PATH = profile
    }
    this.app = spawn(executable, args, {
      env,
      stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe']
    })
    this.app.on('error', error => this.emit('error', error))
    this.app.stdio[3].on('error', error => this.emit('error', error))
    let buffered = ''
    this.app.stdio[4].setEncoding('utf8').on('data', chunk => {
      const messages = (buffered + chunk).split('\0')
      buffered = messages.pop()
      for (const message of messages) this.#receive(JSON.parse(message))
    })
    this.app.stdio[4].on('error', error => this.emit('error', error))
    this.app.stdio[4].on('close', () => {
      for (const call of this.#calls.values()) call.reject(new Error('客户端连接已断开'))
      this.#calls.clear()
      this.emit('disconnect')
    })
  }

  #receive(message) {
    if (message.method) {
      this.emit(message.method, message.params, message.sessionId)
      return
    }
    const call = this.#calls.get(message.id)
    if (!call) return
    this.#calls.delete(message.id)
    if (message.error) call.reject(new Error(message.error.message))
    else call.resolve(message.result)
  }

  send(method, params = {}, sessionId) {
    const id = ++this.#sequence
    return new Promise((resolve, reject) => {
      this.#calls.set(id, {resolve, reject})
      this.app.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + '\0')
    })
  }
}
