import { RemoteHosts } from './remote.mjs'
import { spawn } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'

const world = 'Codex Pulse'
const binding = 'requestMeterSnapshot'
const statusBinding = 'reportMeterStatus'
const pageStates = new Set(['waiting', 'reading', 'connected', 'unavailable', 'missingControls'])
const threadPattern = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i

function readResource(name) {
  return readFileSync(new URL('../ui/' + name, import.meta.url), 'utf8')
}

export function startReader(onUnavailable) {
  const executable = fileURLToPath(new URL('../bin/pulse-core', import.meta.url))
  const reader = spawn(executable, ['reader'], {
    stdio: ['pipe', 'pipe', 'inherit']
  })
  const pending = []
  const lines = createInterface({ input: reader.stdout })
  lines.on('line', line => {
    const respond = pending.shift()
    if (!respond) return
    try {
      respond(JSON.parse(line))
    } catch {
      respond({error: '无法解析用量统计结果'})
    }
  })
  const unavailable = {error: '本地统计进程已断开，请从菜单栏重新启动 ChatGPT 并启用增强。'}
  let stopped = false
  function onStop() {
    if (stopped) return
    stopped = true
    if (!reader.stdin.writableEnded) onUnavailable?.()
    for (const respond of pending.splice(0)) respond(unavailable)
  }
  reader.on('error', onStop)
  reader.stdin.on('error', onStop)
  reader.on('close', onStop)
  return {
    get stopped() {
      return stopped
    },
    read(thread, {details = false} = {}) {
      if (stopped) return Promise.resolve(unavailable)
      return new Promise(resolve => {
        pending.push(resolve)
        reader.stdin.write(JSON.stringify({metrics: true, thread, details}) + '\n')
      })
    },
    close() {
      reader.stdin.end()
    }
  }
}

function isDesktopPage(url) {
  return url.split(/[?#]/, 1)[0] === 'app://-/index.html'
}

export async function install(desktop, preferencesInput) {
  const cards = readResource('cards.js')
  const composer = readResource('composer.js')
  const styles = [readResource('composer.css'), readResource('cards.css')]
  const pages = new Map()
  function invalidate(hostId) {
    for (const [session, page] of pages) {
      if (!page.context) continue
      const executionContextId = page.context
      desktop.send('Runtime.callFunctionOn', {
        executionContextId,
        functionDeclaration: 'function (hostId) { globalThis.refreshMeterSource(hostId) }',
        arguments: [{value: hostId}]
      }, session).catch(error => {
        if (pages.get(session)?.context === executionContextId) reportFailure(error, session)
      })
    }
  }

  const remote = new RemoteHosts({emit: message => desktop.emit('remote', message), invalidate})
  await remote.command({action: 'machines'})
  let activeSession
  let preferences
  const settings = preferencesInput && createInterface({input: preferencesInput})
  settings?.on('line', line => {
    try {
      const command = JSON.parse(line)
      if (command.action) {
        void remote.command(command)
        return
      }
      preferences = command
    } catch {
      console.error('无法解析输入框设置。')
      return
    }
    for (const [session, page] of pages) {
      if (!page.context) continue
      const executionContextId = page.context
      desktop.send('Runtime.callFunctionOn', {
        executionContextId,
        functionDeclaration: 'function (preferences) { globalThis.setMeterPreferences(preferences) }',
        arguments: [{value: preferences}]
      }, session).then(result => {
        if (result.exceptionDetails) throw new Error('无法应用输入框设置。')
      }).catch(error => {
        if (pages.get(session)?.context === executionContextId) reportFailure(error, session)
      })
    }
  })
  const reader = startReader(() => desktop.emit('state', 'failed'))
  const targets = new Set()
  desktop.once('disconnect', () => {
    settings?.close()
    preferencesInput?.destroy()
    activeSession = undefined
    targets.clear()
    pages.clear()
    remote.close()
    reader.close()
  })

  function reportUIState(state, thread) {
    // A stopped reader cannot serve another conversation in this process.
    if (reader.stopped) return
    if (['connected', 'unavailable'].includes(state) && typeof thread === 'string' && threadPattern.test(thread)) {
      desktop.emit('state', state, thread, remote.hostId(thread))
    } else {
      desktop.emit('state', state)
    }
  }

  function reportPageState(session, {state, focused, thread}) {
    if (!pageStates.has(state)) return
    if (focused) activeSession = session
    if (!activeSession) {
      reportUIState('waiting')
      return
    }
    if (session !== activeSession) return
    reportUIState(state, thread)
  }

  function detach(session) {
    pages.delete(session)
    if (activeSession === session) {
      activeSession = undefined
      reportUIState('waiting')
    }
  }

  async function mount(session, frame) {
    const page = pages.get(session)
    if (!page || frame.parentId) return
    if (page.loader === frame.loaderId) return
    if (activeSession === session) reportUIState('waiting')
    if (!isDesktopPage(frame.url)) {
      page.loader = null
      page.context = null
      return
    }
    page.loader = frame.loaderId
    page.context = null
    const {executionContextId} = await desktop.send('Page.createIsolatedWorld', {
      frameId: frame.id, worldName: world
    }, session)
    if (pages.get(session) !== page || page.loader !== frame.loaderId) return
    for (const name of [binding, statusBinding]) {
      await desktop.send('Runtime.addBinding', {name, executionContextId}, session)
    }
    for (const expression of [cards, composer]) {
      const evaluation = await desktop.send('Runtime.evaluate', {
        expression, contextId: executionContextId
      }, session)
      if (evaluation.exceptionDetails) throw new Error(evaluation.exceptionDetails.exception.description)
    }
    if (pages.get(session) !== page || page.loader !== frame.loaderId) return
    // Only live contexts can receive subsequent preferences. Use the latest settings at mount.
    page.context = executionContextId
    const result = await desktop.send('Runtime.callFunctionOn', {
      executionContextId,
      functionDeclaration: 'function (controls, cards, preferences) { globalThis.installMeter(controls, cards, preferences) }',
      arguments: [...styles, preferences].map(value => ({value}))
    }, session)
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception.description)
  }

  async function attach({targetInfo}) {
    const {targetId, type, url} = targetInfo
    if (type !== 'page' || !isDesktopPage(url) || targets.has(targetId)) return
    targets.add(targetId)
    const {sessionId} = await desktop.send('Target.attachToTarget', {targetId, flatten: true})
    if (!targets.has(targetId)) return
    const page = {targetId, context: null}
    pages.set(sessionId, page)
    await desktop.send('Page.enable', {}, sessionId)
    const {frameTree} = await desktop.send('Page.getFrameTree', {}, sessionId)
    if (page.loader === undefined) await mount(sessionId, frameTree.frame)
  }

  async function deliver(event, session) {
    const {name, payload, executionContextId} = event
    const page = pages.get(session)
    if (!page || page.context !== executionContextId) return
    if (name === statusBinding) {
      reportPageState(session, JSON.parse(payload))
      return
    }
    if (name !== binding) return
    const loader = page.loader
    const {thread, request, details, speedDetails, action} = JSON.parse(payload)
    if (!Number.isSafeInteger(request)) return
    const valid = thread === null || (typeof thread === 'string' && threadPattern.test(thread))
    const data = valid
      ? await remote.snapshot(thread, {
          details: details === true, speedDetails: speedDetails === true, action
        }, () => reader.read(thread, {details: thread !== null && details === true}))
      : {error: '当前会话没有可用的用量记录。'}
    if (pages.get(session) !== page || page.loader !== loader) return
    const result = await desktop.send('Runtime.callFunctionOn', {
      executionContextId,
      functionDeclaration: 'function (request, data) { globalThis.receiveMeterSnapshot(request, data) }',
      arguments: [{value: request}, {value: data}]
    }, session)
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception.description)
  }

  function reportFailure(error, session) {
    console.error('Codex Pulse:', error.message)
    if (!activeSession || activeSession === session) desktop.emit('state', 'failed')
  }

  function discover(event) {
    attach(event).catch(error => {
      if (targets.has(event.targetInfo.targetId)) reportFailure(error)
    })
  }

  desktop.on('Target.targetCreated', discover)
  desktop.on('Target.targetInfoChanged', discover)
  desktop.on('Target.detachedFromTarget', ({sessionId}) => detach(sessionId))
  desktop.on('Target.targetDestroyed', ({targetId}) => {
    targets.delete(targetId)
    for (const [session, page] of pages) {
      if (page.targetId === targetId) detach(session)
    }
  })
  desktop.on('Page.frameNavigated', ({frame}, session) => {
    mount(session, frame).catch(error => {
      if (pages.get(session)?.loader === frame.loaderId) reportFailure(error, session)
    })
  })
  desktop.on('Runtime.bindingCalled', (event, session) => {
    deliver(event, session).catch(error => {
      if (pages.get(session)?.context === event.executionContextId) reportFailure(error, session)
    })
  })
  await desktop.send('Target.setDiscoverTargets', {discover: true, filter: [{type: 'page'}]})
}
