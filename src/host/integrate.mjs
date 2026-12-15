import { spawn } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'

const world = 'Codex PowerTools'
const binding = 'requestMeterSnapshot'
const threadPattern = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i

function readResource(name) {
  return readFileSync(new URL('../ui/' + name, import.meta.url), 'utf8')
}

export function startReader() {
  const script = fileURLToPath(new URL('../metrics/reader.py', import.meta.url))
  const reader = spawn('/usr/bin/python3', ['-I', '-B', script], {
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
  const unavailable = {error: '本地统计进程已断开，请重新启动 Codex PowerTools'}
  let stopped = false
  function onStop() {
    stopped = true
    for (const respond of pending.splice(0)) respond(unavailable)
  }
  reader.on('error', onStop)
  reader.stdin.on('error', onStop)
  reader.on('close', onStop)
  return {
    read(thread) {
      if (stopped) return Promise.resolve(unavailable)
      return new Promise(resolve => {
        pending.push(resolve)
        reader.stdin.write(JSON.stringify({metrics: true, thread}) + '\n')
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

export async function install(desktop) {
  const cards = readResource('cards.js')
  const composer = readResource('composer.js')
  const styles = [readResource('composer.css'), readResource('cards.css')]
  const reader = startReader()
  const pages = new Map()
  const targets = new Set()
  desktop.once('disconnect', () => {
    pages.clear()
    reader.close()
  })

  async function mount(session, frame) {
    const page = pages.get(session)
    if (!page || frame.parentId) return
    if (!isDesktopPage(frame.url)) {
      page.loader = null
      page.context = null
      return
    }
    if (page.loader === frame.loaderId && page.context !== null) return
    page.loader = frame.loaderId
    page.context = null
    const {executionContextId} = await desktop.send('Page.createIsolatedWorld', {
      frameId: frame.id, worldName: world
    }, session)
    if (page.loader !== frame.loaderId || page.context === executionContextId) return
    page.context = executionContextId
    await desktop.send('Runtime.addBinding', {name: binding, executionContextId}, session)
    for (const expression of [cards, composer]) {
      const evaluation = await desktop.send('Runtime.evaluate', {
        expression, contextId: executionContextId
      }, session)
      if (evaluation.exceptionDetails) throw new Error(evaluation.exceptionDetails.exception.description)
    }
    const result = await desktop.send('Runtime.callFunctionOn', {
      executionContextId,
      functionDeclaration: 'function (controls, cards) { globalThis.installMeter(controls, cards) }',
      arguments: styles.map(value => ({value}))
    }, session)
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception.description)
  }

  async function attach({targetInfo}) {
    const {targetId, type, url} = targetInfo
    if (type !== 'page' || !isDesktopPage(url) || targets.has(targetId)) return
    targets.add(targetId)
    const {sessionId} = await desktop.send('Target.attachToTarget', {targetId, flatten: true})
    const page = {context: null}
    pages.set(sessionId, page)
    await desktop.send('Page.enable', {}, sessionId)
    const {frameTree} = await desktop.send('Page.getFrameTree', {}, sessionId)
    await mount(sessionId, frameTree.frame)
  }

  async function deliver(event, session) {
    const {name, payload, executionContextId} = event
    if (name !== binding || pages.get(session)?.context !== executionContextId) return
    const {thread, request} = JSON.parse(payload)
    if (!Number.isSafeInteger(request)) return
    const valid = thread === null || (typeof thread === 'string' && threadPattern.test(thread))
    const data = valid ? await reader.read(thread) : {error: '当前会话没有可用的本地用量记录。'}
    if (pages.get(session)?.context !== executionContextId) return
    const result = await desktop.send('Runtime.callFunctionOn', {
      executionContextId,
      functionDeclaration: 'function (request, data) { globalThis.receiveMeterSnapshot(request, data) }',
      arguments: [{value: request}, {value: data}]
    }, session)
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception.description)
  }

  function report(error) {
    console.error('Codex PowerTools:', error.message)
  }
  desktop.on('Target.targetCreated', event => attach(event).catch(report))
  desktop.on('Target.targetInfoChanged', event => attach(event).catch(report))
  desktop.on('Target.detachedFromTarget', ({sessionId}) => pages.delete(sessionId))
  desktop.on('Target.targetDestroyed', ({targetId}) => targets.delete(targetId))
  desktop.on('Page.frameNavigated', ({frame}, session) => mount(session, frame).catch(report))
  desktop.on('Runtime.bindingCalled', (event, session) => deliver(event, session).catch(report))
  await desktop.send('Target.setDiscoverTargets', {discover: true, filter: [{type: 'page'}]})
}
