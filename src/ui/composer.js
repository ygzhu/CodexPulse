globalThis.installMeter = (controlsCSS, cardsCSS, initialPreferences) => {
  if (globalThis.receiveMeterSnapshot) return

  const rootSelector = '[data-codex-composer-root]'
  const modelSelector = '[data-composer-trailing-controls] button[data-composer-navigation-target="reasoning"]'
  const marker = '[data-above-composer-conversation-id]'
  const hoverDelay = 200
  const leaveDelay = 220
  let preferences = initialPreferences ?? {
    context: true, session: true, quota: true, theme: 'system', refreshSeconds: 4
  }
  let refreshTimer

  function pick(chinese, english) {
    return preferences.language === 'en' ? english : chinese
  }

  function coreMessage(message) {
    if (preferences.language !== 'en' || !Object.hasOwn(preferences.coreMessages ?? {}, message)) return message
    return preferences.coreMessages[message]
  }

  const labels = {
    get context() { return pick('上下文', 'Context') },
    get session() { return pick('会话统计', 'Session') },
    get quota() { return pick('账号额度', 'Quota') }
  }

  function enabledKinds() {
    return Object.keys(labels).filter(kind => preferences[kind])
  }
  const mounts = new Map()
  const requests = new Map()
  let lastStatus
  let sequence = 0
  let active = null
  let openTimer
  let closeTimer

  function element(tag, parent, className) {
    const node = document.createElement(tag)
    if (className) node.className = className
    parent.append(node)
    return node
  }

  function shadow(host, css) {
    const root = host.attachShadow({mode: 'open'})
    element('style', root).textContent = css
    return root
  }

  function icon(button, kind) {
    const namespace = 'http://www.w3.org/2000/svg'
    const svg = document.createElementNS(namespace, 'svg')
    svg.setAttribute('viewBox', '0 0 24 24')
    svg.setAttribute('width', '17')
    svg.setAttribute('height', '17')
    svg.setAttribute('fill', 'none')
    svg.setAttribute('stroke', 'currentColor')
    svg.setAttribute('stroke-width', '2.1')
    svg.setAttribute('stroke-linecap', 'round')
    svg.setAttribute('aria-hidden', 'true')
    button.append(svg)
    function circle(radius) {
      const ring = document.createElementNS(namespace, 'circle')
      ring.setAttribute('cx', '12')
      ring.setAttribute('cy', '12')
      ring.setAttribute('r', radius)
      svg.append(ring)
      return ring
    }
    if (kind === 'session') {
      const gauge = document.createElementNS(namespace, 'path')
      gauge.setAttribute('d', 'M3 18a10 10 0 1 1 18 0 M12 16l5-7')
      svg.append(gauge)
      const pivot = circle(1.1)
      pivot.setAttribute('cy', '16')
    } else if (kind === 'quota') {
      circle(9.5)
      circle(5.5)
    } else {
      circle(9).setAttribute('opacity', '.27')
      const arc = circle(9)
      arc.setAttribute('pathLength', '100')
      arc.setAttribute('transform', 'rotate(-90 12 12)')
      return arc
    }
  }

  const panel = document.createElement('div')
  panel.dataset.codexMeterPanel = ''
  panel.hidden = true
  const popover = shadow(panel, controlsCSS)
  element('style', popover).textContent = cardsCSS
  const scroll = element('div', popover, 'scroll')
  const tabs = element('div', scroll, 'tabs')
  const source = element('div', scroll, 'remote-source')
  element('span', source).textContent = 'SSH'
  const alias = element('strong', source)
  const content = element('div', scroll)
  for (const [kind, text] of Object.entries(labels)) {
    const tab = element('button', tabs)
    tab.type = 'button'
    tab.textContent = text
    tab.dataset.kind = kind
    tab.onclick = () => show(active.mount, kind)
  }

  function placePanel() {
    if (!active) return
    const {mount, kind} = active
    const folded = mount.host.hasAttribute('data-folded')
    tabs.hidden = !folded
    const button = mount.buttons[folded ? enabledKinds()[0] : kind]
    for (const control of Object.values(mount.buttons)) {
      control.setAttribute('aria-expanded', String(control === button))
    }
    const rect = button.getBoundingClientRect()
    if (!rect.width || rect.bottom <= 0 || rect.top >= innerHeight) return hide()
    const center = rect.left + rect.width / 2
    const width = panel.offsetWidth
    const left = Math.max(10, Math.min(innerWidth - width - 10, center - width * 0.58))
    panel.style.left = left + 'px'
    panel.style.setProperty('--arrow', Math.min(width - 16, Math.max(16, center - left)) + 'px')
    const below = rect.top < innerHeight - rect.bottom
    const available = below ? innerHeight - rect.bottom : rect.top
    panel.toggleAttribute('data-below', below)
    scroll.style.maxHeight = Math.max(0, available - 24) + 'px'
    panel.style.top = below ? rect.bottom + 12 + 'px' : 'auto'
    panel.style.bottom = below ? 'auto' : innerHeight - rect.top + 12 + 'px'
  }

  function remoteUnavailable(data) {
    return data.remote && data.remote.status !== 'ready'
  }

  function drawRemoteNotice(mount) {
    const {remote, error} = mount.data
    const message = coreMessage(remote.message || error)
    content.replaceChildren()
    const notice = element('section', content, 'remote-notice')
    if (remote.status === 'busy' || remote.status === 'idle') {
      element('p', notice).textContent = message || pick('正在连接远程机器…', 'Connecting to remote machine…')
      return
    }

    const heading = element('strong', notice)
    if (remote.disabled || remote.status === 'disabled' || remote.removed) {
      heading.textContent = remote.removed
        ? pick('机器已移除', 'Machine removed')
        : pick('远程统计已停用', 'Remote statistics paused')
      if (message) element('p', notice).textContent = message
      element('p', notice).textContent = pick(
        '请在 Codex Pulse 的「偏好设置 → 远程机器」中管理。',
        'Open Preferences → Remote machines in Codex Pulse to manage this machine.'
      )
      return
    }
    const needsApproval = !remote.authorized || remote.status === 'changed' || remote.status === 'deployment'
    if (needsApproval) {
      const titles = {
        changed: pick('需要重新授权', 'New approval required'),
        deployment: pick('需要更新远程组件', 'Remote component update required')
      }
      heading.textContent = titles[remote.status] || pick('启用远程统计', 'Enable remote statistics')
      if (remote.status !== 'denied' && message) element('p', notice).textContent = message
      element('p', notice).textContent = pick(
        '确认后将在这台机器上安装统计组件，读取 Codex 会话日志并缓存统计结果。聊天正文保留在远端。',
        'Once approved, Codex Pulse installs a helper on this machine to read session logs and cache statistics. Chat text stays on the remote machine.'
      )
    } else {
      const titles = {
        offline: pick('远程机器离线', 'Remote machine offline'),
        auth: pick('SSH 需要重新认证', 'SSH authentication required')
      }
      heading.textContent = titles[remote.status] || pick('远程统计不可用', 'Remote statistics unavailable')
      if (message) element('p', notice).textContent = message
      element('p', notice).textContent = pick(
        '可在 Codex Pulse 偏好设置中管理此机器。',
        'Manage this machine in Codex Pulse preferences.'
      )
    }
    const actions = element('div', notice, 'remote-actions')
    if (needsApproval) {
      const cancel = element('button', actions)
      cancel.type = 'button'
      cancel.textContent = pick('暂不启用', 'Not now')
      cancel.onclick = hide
    }
    const button = element('button', actions, 'primary')
    button.type = 'button'
    button.textContent = needsApproval
      ? pick('授权并安装…', 'Authorize and install…')
      : pick('重试', 'Retry')
    button.onclick = event => {
      if (!event.isTrusted || active?.mount !== mount || !button.isConnected) return
      if (currentThread(mount.model.closest(rootSelector)) !== mount.thread) return
      // The native app confirms the host and grants access. The page supplies only the thread.
      refresh(mount, needsApproval ? 'requestAuthorization' : 'retry')
    }
  }

  function draw() {
    const {mount, kind} = active
    const data = mount.data
    source.hidden = !data?.remote
    alias.textContent = data?.remote?.alias || ''
    alias.title = alias.textContent
    let message
    if (!mount.thread && kind !== 'quota') {
      message = pick('发送第一条消息后，这里会显示' + labels[kind] + '。', 'Send a message to see usage for this conversation.')
    } else if (!data) {
      message = pick('正在读取用量…', 'Reading usage…')
    } else if (data.error) {
      message = coreMessage(data.error)
    }
    if (data && remoteUnavailable(data)) {
      drawRemoteNotice(mount)
    } else if (message) {
      content.replaceChildren()
      element('p', content, 'notice').textContent = message
    } else {
      globalThis.renderMeterCard(content, kind, data, preferences)
    }
    placePanel()
  }

  function hide() {
    clearTimeout(openTimer)
    clearTimeout(closeTimer)
    if (!active) return
    for (const button of Object.values(active.mount.buttons)) button.setAttribute('aria-expanded', 'false')
    active = null
    reportStatus()
    panel.hidden = true
    alias.textContent = ''
    alias.title = ''
    content.replaceChildren()
  }

  function show(mount, kind) {
    if (showing(mount, kind)) {
      clearTimeout(closeTimer)
      return
    }
    hide()
    if (!mount.host.isConnected || !preferences[kind]) return
    active = {mount, kind}
    for (const tab of tabs.children) {
      tab.hidden = !preferences[tab.dataset.kind]
      tab.setAttribute('aria-expanded', String(tab.dataset.kind === kind))
    }
    panel.toggleAttribute('data-dark', mount.host.hasAttribute('data-dark'))
    panel.hidden = false
    scroll.scrollTop = 0
    if (performance.now() - mount.receivedAt > preferences.refreshSeconds * 1000) mount.data = null
    draw()
    reportStatus()
    refresh(mount)
  }

  function deferHide() {
    clearTimeout(openTimer)
    clearTimeout(closeTimer)
    closeTimer = setTimeout(hide, leaveDelay)
  }
  panel.onpointerenter = () => clearTimeout(closeTimer)
  panel.onpointerleave = deferHide
  panel.onmousedown = event => event.preventDefault()
  content.addEventListener('refresh', () => refresh(active.mount))
  window.addEventListener('blur', () => {
    hide()
    reportStatus()
  })
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape') hide()
  }, true)
  document.addEventListener('pointerdown', event => {
    if (active && event.target !== panel && event.target !== active.mount.host) hide()
  }, true)

  function currentThread(root) {
    return root?.querySelector(marker)?.dataset.aboveComposerConversationId || null
  }

  function currentMount() {
    if (active) return active.mount
    if (mounts.size === 1) return mounts.values().next().value
    const focusedRoot = document.activeElement?.closest(rootSelector)
    for (const mount of mounts.values()) {
      if (focusedRoot?.contains(mount.host)) return mount
    }
  }

  function connectionState(mount) {
    if (document.hidden) return 'waiting'
    if (!mount && mounts.size === 0) {
      for (const root of document.querySelectorAll(rootSelector)) {
        const toolbar = root.querySelector('[data-composer-trailing-controls]')
        if (currentThread(root) && toolbar?.checkVisibility() && toolbar.offsetWidth) return 'missingControls'
      }
    }
    if (!mount?.thread || !mount.host.isConnected) return 'waiting'
    if (!mount.host.hidden && !mount.host.offsetWidth) return 'waiting'
    if (currentThread(mount.model.closest(rootSelector)) !== mount.thread) return 'waiting'
    if (!mount.data) return 'reading'
    if (mount.data.error || remoteUnavailable(mount.data)) return 'unavailable'
    return 'connected'
  }

  function reportStatus() {
    if (!globalThis.reportMeterStatus) return
    const mount = currentMount()
    const state = connectionState(mount)
    const thread = state === 'connected' || state === 'unavailable' ? mount.thread : undefined
    const status = JSON.stringify({state, focused: document.hasFocus(), thread})
    if (status === lastStatus) return
    lastStatus = status
    globalThis.reportMeterStatus(status)
  }

  function showing(mount, kind) {
    return active?.mount === mount && active.kind === kind
  }

  function refresh(mount, action) {
    if (mount.pending) {
      // A user action supersedes a pending poll but never duplicates another action.
      if (!action || requests.get(mount.pending).action) return
      requests.delete(mount.pending)
    }
    if (!mount.thread && !showing(mount, 'quota')) return
    const request = ++sequence
    mount.pending = request
    const details = showing(mount, 'context')
    const speedDetails = showing(mount, 'session')
    requests.set(request, {mount, details, speedDetails, action})
    globalThis.requestMeterSnapshot(JSON.stringify({thread: mount.thread, request, details, speedDetails, action}))
  }

  globalThis.refreshMeterSource = hostId => {
    const current = currentMount()
    for (const mount of mounts.values()) {
      if (!mount.thread || (hostId && mount.data?.remote?.id !== hostId)) continue
      requests.delete(mount.pending)
      mount.pending = null
      mount.data = null
      updateArc(mount)
      if (active?.mount === mount) draw()
      // A native consent dialog takes focus. Refresh the selected thread
      // even if the user stays in the menu bar after confirming.
      if (mount === current && !document.hidden) refresh(mount)
    }
    reportStatus()
  }

  globalThis.failMeterRequests = error => {
    for (const request of requests.keys()) {
      globalThis.receiveMeterSnapshot(request, {error})
    }
  }

  globalThis.receiveMeterSnapshot = (request, data) => {
    const pending = requests.get(request)
    if (!pending) return
    const {mount, details, speedDetails} = pending
    requests.delete(request)
    mount.pending = null
    if (!mount.host.isConnected) return
    if (currentThread(mount.model.closest(rootSelector)) !== mount.thread) return
    const available = !data.error && !remoteUnavailable(data)
    if (available && (data.selected || null) !== mount.thread) return
    mount.receivedAt = performance.now()
    if (showing(mount, 'quota') || JSON.stringify(data) !== JSON.stringify(mount.data)) {
      mount.data = data
      updateArc(mount)
      if (active?.mount === mount) draw()
      reportStatus()
    }
    // A different card can open while a request is pending, even if the summary is unchanged.
    if (!available) return
    if (!details && showing(mount, 'context')) refresh(mount)
    if (data.remote && !speedDetails && showing(mount, 'session')) refresh(mount)
  }

  function updateArc(mount) {
    const data = mount.data
    let percent = mount.nativePercent
    if (percent == null && data?.limit) percent = Math.round(100 * data.used / data.limit)
    mount.arc.setAttribute('stroke-dasharray', (percent ?? 0) + ' 100')
    mount.arc.style.opacity = percent > 0 ? '1' : '0'
    mount.buttons.context.ariaLabel = percent == null
      ? labels.context
      : pick('上下文用量 ', 'Context usage ') + percent + '%'
  }

  function createMount(model, thread) {
    const host = document.createElement('span')
    host.dataset.codexMeters = ''
    host.lang = panel.lang
    const controls = shadow(host, controlsCSS)
    const mount = {model, thread, host, slot: model.parentElement, buttons: {}}
    for (const [kind, text] of Object.entries(labels)) {
      const button = element('button', controls)
      button.type = 'button'
      button.ariaLabel = text
      button.dataset.kind = kind
      button.setAttribute('aria-expanded', 'false')
      mount.buttons[kind] = button
      const arc = icon(button, kind)
      if (arc) mount.arc = arc
      button.onpointerenter = () => {
        clearTimeout(closeTimer)
        clearTimeout(openTimer)
        if (active) show(mount, kind)
        else openTimer = setTimeout(() => show(mount, kind), hoverDelay)
      }
      button.onpointerleave = deferHide
      button.onmousedown = event => event.preventDefault()
      button.onclick = () => show(mount, kind)
      button.onblur = deferHide
    }
    model.before(host)
    resize.observe(mount.slot)
    resize.observe(model)
    return mount
  }

  function dispose(mount) {
    if (active?.mount === mount) hide()
    if (mount.pending) requests.delete(mount.pending)
    resize.unobserve(mount.model)
    resize.unobserve(mount.slot)
    mount.host.remove()
    mount.native?.removeAttribute('data-meter-replaced')
  }

  function layout(mount) {
    const {model, host} = mount
    const slot = mount.slot.getBoundingClientRect()
    const available = model.getBoundingClientRect().left - slot.left
    const enabled = enabledKinds()
    const folded = enabled.length > 1 && available < 70
    host.hidden = !enabled.length
    host.toggleAttribute('data-compact', available < 96)
    host.toggleAttribute('data-folded', folded)
    for (const [kind, button] of Object.entries(mount.buttons)) {
      button.hidden = !preferences[kind] || (folded && kind !== enabled[0])
    }
  }

  const resize = new ResizeObserver(() => {
    for (const mount of mounts.values()) layout(mount)
    placePanel()
  })

  function reconcile() {
    const visible = new Map()
    for (const root of document.querySelectorAll(rootSelector)) {
      const thread = currentThread(root)
      for (const model of root.querySelectorAll(modelSelector)) {
        if (model.checkVisibility() && model.offsetWidth) visible.set(model, thread)
      }
    }
    for (const [model, mount] of mounts) {
      if (visible.get(model) !== mount.thread || mount.host.nextElementSibling !== model ||
          model.parentElement !== mount.slot) {
        dispose(mount)
        mounts.delete(model)
      }
    }
    const dark = preferences.theme === 'dark' ||
      (preferences.theme === 'system' && getComputedStyle(document.documentElement).colorScheme === 'dark')
    for (const [model, thread] of visible) {
      const mount = mounts.get(model) || createMount(model, thread)
      mounts.set(model, mount)
      mount.host.toggleAttribute('data-dark', dark)
      const ring = model.closest('[data-composer-trailing-controls]').querySelector(
        '[role="img"][aria-label^="上下文用量"], [role="img"][aria-label^="Context usage"]'
      )
      const native = ring?.parentElement.childElementCount === 1 && ring.parentElement.tagName === 'SPAN'
        ? ring.parentElement : ring
      if (native !== mount.native) {
        mount.native?.removeAttribute('data-meter-replaced')
        mount.native = native
      }
      native?.toggleAttribute('data-meter-replaced', preferences.context)
      mount.nativePercent = ring?.ariaLabel.match(/([0-9]+)%/)?.[1]
      updateArc(mount)
      layout(mount)
    }
    reportStatus()
    const current = currentMount()
    if (current?.thread && !current.data && document.hasFocus()) refresh(current)
    if (active) {
      panel.toggleAttribute('data-dark', dark)
      placePanel()
    }
  }

  function poll() {
    if (document.hidden) return
    const current = currentMount()
    // A native reconnect or grant change explicitly refreshes the affected host.
    if (['offline', 'auth', 'disabled', 'deployment'].includes(current?.data?.remote?.status)) return
    if (active) {
      refresh(active.mount)
    } else if (document.hasFocus()) {
      // A newly selected thread can appear before its first log is readable.
      if (current?.thread && current.data?.error) return refresh(current)
      if (!preferences.context) return
      // Use the native ring while idle to avoid re-reading large logs across windows.
      const focused = document.activeElement.closest(rootSelector)
      for (const mount of mounts.values()) {
        if (mount.nativePercent == null && focused?.contains(mount.host)) refresh(mount)
      }
    }
  }

  globalThis.setMeterPreferences = next => {
    preferences = next
    if (!panel.isConnected) return
    panel.lang = pick('zh-CN', 'en')
    for (const tab of tabs.children) {
      tab.textContent = labels[tab.dataset.kind]
      tab.hidden = !preferences[tab.dataset.kind]
    }
    for (const mount of mounts.values()) {
      mount.host.lang = panel.lang
      mount.buttons.session.ariaLabel = labels.session
      mount.buttons.quota.ariaLabel = labels.quota
    }
    if (active && !preferences[active.kind]) hide()
    clearInterval(refreshTimer)
    refreshTimer = setInterval(poll, preferences.refreshSeconds * 1000)
    reconcile()
    if (active) draw()
  }

  function start() {
    element('style', document.head).textContent = '[data-meter-replaced] {display: none !important}'
    document.body.append(panel)
    let pending = false
    function schedule() {
      if (pending) return
      pending = true
      requestAnimationFrame(() => {
        pending = false
        reconcile()
      })
    }
    new MutationObserver(schedule).observe(document.documentElement, {
      subtree: true, childList: true, attributes: true,
      attributeFilter: ['data-above-composer-conversation-id', 'aria-label', 'data-composer-navigation-target', 'data-composer-rows']
    })
    new MutationObserver(schedule).observe(document.documentElement, {attributes: true})
    window.addEventListener('resize', schedule)
    window.addEventListener('focus', schedule)
    document.addEventListener('focusin', schedule)
    document.addEventListener('scroll', placePanel, true)
    document.addEventListener('visibilitychange', () => {
      if (document.hidden) {
        hide()
        reportStatus()
      } else {
        schedule()
      }
    })
    globalThis.setMeterPreferences(preferences)
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start, {once: true})
  else start()
}
