(() => {
  const categories = [
    { key: 'messages', label: '消息', color: 'blue', detail: '用户与助手的可见消息正文。' },
    { key: 'instructions', label: '系统提示', color: 'orange', detail: '可见的系统、开发者指令和环境信息。' },
    { key: 'tools', label: '工具定义', color: 'teal', detail: '日志中记录的工具说明和参数定义。' },
    { key: 'agents', label: 'AGENTS.md', color: 'purple', detail: '会话载入的 AGENTS.md 项目指令。' },
    { key: 'skills', label: '技能', color: 'brown', detail: '会话载入的技能清单和说明。' },
    { key: 'calls', label: '工具调用', color: 'indigo', detail: '调用工具时使用的名称、参数和输入。' },
    { key: 'results', label: '工具输出', color: 'slate', detail: '工具返回的可见文本，包含读取的文件内容。' }
  ]
  const dayMinutes = 24 * 60
  const sampleTime = new Intl.DateTimeFormat('zh-CN', {
    month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit'
  })

  function append(parent, tag, className, text) {
    const element = document.createElement(tag)
    element.className = className
    if (text !== undefined) element.textContent = text
    parent.append(element)
    return element
  }

  const tokensPerK = 1000

  function formatTokens(tokens, {showSign = false} = {}) {
    if (!Number.isFinite(tokens)) return '—'
    const sign = showSign && tokens > 0 ? '+' : ''
    return sign + (tokens / tokensPerK) + 'K'
  }

  function percent(part, total) {
    return (100 * part / total).toFixed(1) + '%'
  }

  function speedText(value) {
    return Number.isFinite(value) ? value.toFixed(1) + ' tok/s' : '—'
  }

  function row(parent, label, value) {
    const line = append(parent, 'div', 'meter-row')
    append(line, 'span', 'meter-muted', label)
    append(line, 'strong', 'meter-value', value)
    return line
  }

  function barSegment(bar, color, fraction) {
    const segment = append(bar, 'span', color)
    segment.style.width = Math.min(100, 100 * fraction) + '%'
  }

  const rankLimit = 3
  const groupLabels = {user: '用户消息', assistant: '助手回复', unclassified: '未分类'}

  function renderBreakdown(details, groups, total) {
    const keys = Object.keys(groups)
      .filter(key => groups[key] > 0)
      .sort((left, right) => groups[right] - groups[left])
    if (!keys.length) return
    const list = append(details, 'div', 'meter-breakdown')
    function addGroup(label, tokens) {
      const line = append(list, 'div', 'meter-group')
      append(line, 'span', '', label)
      const track = append(line, 'span', 'meter-group-track')
      barSegment(track, 'blue', tokens / total)
      append(line, 'strong', '', formatTokens(tokens))
    }
    for (const key of keys.slice(0, rankLimit)) {
      addGroup(groupLabels[key] || key, groups[key])
    }
    const rest = keys.slice(rankLimit)
    if (rest.length) {
      const remaining = rest.reduce((sum, key) => sum + groups[key], 0)
      let label = '其余 ' + rest.length + ' 项'
      if (rest.includes('unclassified')) label += '（含未分类）'
      addGroup(label, remaining)
    }
  }

  function tokenRow(parent, item, tokens, total, {rank, groups} = {}) {
    let line
    if (item.detail) {
      const details = append(parent, 'details', 'meter-details')
      details.dataset.detail = item.key
      line = append(details, 'summary', 'meter-row')
      if (groups) renderBreakdown(details, groups, tokens)
      append(details, 'p', 'meter-note', item.detail + '估算约 ' + formatTokens(tokens) + ' Token。')
    } else {
      line = append(parent, 'div', 'meter-row')
    }
    const swatch = append(line, 'span', 'meter-swatch ' + item.color)
    if (rank && rank <= rankLimit) {
      swatch.classList.add('meter-rank')
      swatch.textContent = rank
    }
    append(line, 'span', 'meter-category', item.label)
    append(line, 'span', 'meter-muted meter-count', formatTokens(tokens))
    append(line, 'strong', 'meter-ratio', percent(tokens, total))
  }

  function cacheShare(data) {
    if (!Number.isFinite(data.cached) || !(data.input > 0)) return null
    if (data.cached < 0 || data.cached > data.input) return null
    return data.cached / data.input
  }

  function renderWindowHistory(card, data) {
    const history = append(card, 'div', 'meter-history')
    const delta = append(history, 'span', '', '较上次 ')
    append(delta, 'strong', '', formatTokens(data.contextDelta, {showSign: true}))
    delta.title = '相邻两次同容量记录的 Token 净变化，压缩后重新计算。'
    if (!data.compactionCount) return
    const count = '压缩 ' + data.compactionCount + ' 次'
    const recent = Number.isFinite(data.lastCompactedAt) ? ' · 最近 ' + sampleTime.format(data.lastCompactedAt) : ''
    append(history, 'span', '', count + recent)
  }

  function renderContext(card, data) {
    const heading = row(card, '上下文窗口', data.limit ? '总量实测 · 分类估算' : '')
    heading.classList.add('meter-heading')
    if (!data.limit) {
      renderWindowHistory(card, data)
      append(card, 'p', 'meter-note', '正在等待当前窗口的首次用量记录。')
      return
    }
    const usage = append(card, 'div', 'meter-row')
    append(usage, 'strong', 'meter-title', '已使用 ' + percent(data.used, data.limit))
    append(usage, 'span', 'meter-muted', formatTokens(data.used) + ' / ' + formatTokens(data.limit))
    const bar = append(card, 'div', 'meter-bar')
    if (Object.keys(data.categories).length === 0) {
      barSegment(bar, 'blue', data.used / data.limit)
      renderWindowHistory(card, data)
      append(card, 'p', 'meter-note', '正在估算分类用量…')
      return
    }
    const visible = categories
      .filter(item => data.categories[item.key] > 0)
      .sort((left, right) => data.categories[right.key] - data.categories[left.key])
    const estimate = visible.reduce((sum, item) => sum + data.categories[item.key], 0)
    // The measured total fixes the bar's endpoint, even if the local estimate is too large.
    if (estimate > data.used) {
      barSegment(bar, 'blue', data.used / data.limit)
    } else {
      for (const item of visible) {
        barSegment(bar, item.color, data.categories[item.key] / data.limit)
      }
      barSegment(bar, 'unclassified', (data.used - estimate) / data.limit)
    }
    renderWindowHistory(card, data)
    for (const [index, item] of visible.entries()) {
      tokenRow(card, item, data.categories[item.key], data.limit, {
        rank: index + 1,
        groups: data.breakdown[item.key]
      })
    }
    tokenRow(card, { label: '剩余空间', color: 'empty' }, Math.max(0, data.limit - data.used), data.limit)
    if (estimate > data.used) {
      append(card, 'p', 'meter-note', '分类估算合计高于实测，用量条仅显示实测值。')
    } else if (estimate < data.used) {
      append(card, 'p', 'meter-note', '浅蓝为实测与估算的差额，占比按总窗口计算。')
    }
    const cache = append(card, 'div', 'meter-separated meter-cache')
    const share = cacheShare(data)
    if (share === null) {
      append(cache, 'p', 'meter-note', '本次用量记录未提供可用的缓存明细。')
      return
    }
    const cacheBar = append(cache, 'div', 'meter-bar')
    barSegment(cacheBar, 'blue', share)
    barSegment(cacheBar, 'orange', 1 - share)
    tokenRow(cache, { label: '缓存复用输入', color: 'blue' }, data.cached, data.input)
    tokenRow(cache, { label: '本次新增输入', color: 'orange' }, data.input - data.cached, data.input)
  }

  function svgElement(parent, tag, attributes) {
    const element = document.createElementNS('http://www.w3.org/2000/svg', tag)
    for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value)
    parent.append(element)
    return element
  }

  function renderChart(card, data) {
    const samples = [...data.speeds, ...data.hits]
    if (!samples.length) return
    const plot = append(card, 'div', 'meter-plot')
    const header = append(plot, 'div', 'meter-chart-header')
    const caption = '近期吞吐与缓存'
    const count = '速度 ' + data.speeds.length + ' 条 · 缓存 ' + data.hits.length + ' 次'
    const title = append(header, 'span', '', caption)
    const readout = append(header, 'span', '', count)
    const width = 260
    const height = 50
    const graph = svgElement(plot, 'svg', { viewBox: '-4 -5 268 60', role: 'img', 'aria-label': caption })
    const first = Math.min(...samples.map(point => point.at))
    const last = Math.max(...samples.map(point => point.at))
    const speedScale = Math.max(1, ...data.speeds.map(point => point.value))
    const points = []
    function series({ records, scale, color, kind, fill }) {
      if (!records.length) return
      const line = records.map(record => ({
        x: first === last ? width / 2 : width * (record.at - first) / (last - first),
        y: height * (1 - record.value / scale),
        record,
        kind,
        color
      }))
      points.push(...line)
      const coords = line.map(point => point.x + ',' + point.y).join(' ')
      if (fill && line.length > 1) {
        const gradient = svgElement(graph, 'linearGradient', { id: 'meter-fade', x2: 0, y2: 1 })
        svgElement(gradient, 'stop', { offset: 0, 'stop-color': color, 'stop-opacity': 0.20 })
        svgElement(gradient, 'stop', { offset: 1, 'stop-color': color, 'stop-opacity': 0 })
        const area = [line[0].x + ',' + height, coords, line.at(-1).x + ',' + height]
        svgElement(graph, 'polygon', { points: area.join(' '), fill: 'url(#meter-fade)' })
      }
      svgElement(graph, 'polyline', { points: coords, fill: 'none', stroke: color, 'stroke-width': 1.8 })
      const end = line.at(-1)
      svgElement(graph, 'circle', { cx: end.x, cy: end.y, r: 2.8, fill: color })
    }
    if (data.speeds.length) {
      const mean = data.speeds.reduce((sum, point) => sum + point.value, 0) / data.speeds.length
      const y = height * (1 - mean / speedScale)
      svgElement(graph, 'line', {
        x1: 0, x2: width, y1: y, y2: y, stroke: 'var(--meter-subtle)', 'stroke-dasharray': '3 4', opacity: 0.45
      })
    }
    series({ records: data.speeds, scale: speedScale, color: 'var(--chart-blue)', kind: 'speed', fill: true })
    series({ records: data.hits, scale: 100, color: 'var(--chart-green)', kind: 'hit' })
    const legend = append(plot, 'div', 'meter-chart-header')
    if (data.speeds.length) append(legend, 'span', 'meter-series speed', '速度 (tok/s)')
    if (data.hits.length) append(legend, 'span', 'meter-series hit', '缓存命中率 (%)')
    const breakdown = append(plot, 'div', 'meter-chart-header meter-sample')
    breakdown.hidden = true
    const durationOrInput = append(breakdown, 'span', '')
    const outputOrReuse = append(breakdown, 'span', '')
    const marker = svgElement(graph, 'circle', { r: 3.8, visibility: 'hidden', stroke: 'var(--meter-bg)' })
    function inspect(event) {
      const cursor = new DOMPoint(event.clientX, event.clientY).matrixTransform(graph.getScreenCTM().inverse())
      const distance = point => Math.hypot(point.x - cursor.x, point.y - cursor.y)
      const nearest = points.reduce((best, point) => {
        if (point.x === best.x && point.y === best.y && point.kind !== best.kind) {
          // Let both series be inspected when their samples occupy the same pixel.
          const preferred = cursor.y < point.y ? 'hit' : 'speed'
          return point.kind === preferred ? point : best
        }
        return distance(point) < distance(best) ? point : best
      })
      const {record, kind} = nearest
      const time = new Date(record.at).toLocaleTimeString('zh-CN')
      title.className = 'meter-series ' + kind
      readout.className = 'meter-sample'
      if (kind === 'speed') {
        title.textContent = '消息完成 · ' + time
        readout.textContent = speedText(record.value)
        durationOrInput.textContent = '生成 ' + record.durationMs / 1000 + ' 秒'
        outputOrReuse.textContent = '输出 ' + formatTokens(record.output)
      } else {
        title.textContent = '模型请求 · ' + time
        readout.textContent = '命中 ' + record.value.toFixed(1) + '%'
        durationOrInput.textContent = '输入 ' + formatTokens(record.input)
        outputOrReuse.textContent = '复用 ' + formatTokens(record.cached)
      }
      legend.hidden = true
      breakdown.hidden = false
      marker.setAttribute('cx', nearest.x)
      marker.setAttribute('cy', nearest.y)
      marker.setAttribute('fill', nearest.color)
      marker.setAttribute('visibility', 'visible')
    }
    graph.addEventListener('pointerenter', inspect)
    graph.addEventListener('pointermove', inspect)
    graph.addEventListener('pointerleave', () => {
      title.className = ''
      readout.className = ''
      title.textContent = caption
      readout.textContent = count
      legend.hidden = false
      breakdown.hidden = true
      marker.setAttribute('visibility', 'hidden')
    })
  }

  function renderSession(card, data) {
    row(card, '会话统计', '速度按已完成消息统计').classList.add('meter-heading')
    row(card, '轮次 / 模型请求', (data.turns ?? '—') + ' / ' + (data.steps ?? '—'))
    row(card, '实际模型', data.model || '—')
    row(card, '累计 Token', formatTokens(data.totalTokens))
    row(card, '平均速度', speedText(data.averageSpeed))
    row(card, '峰值速度', speedText(data.peakSpeed))
    row(card, data.speedEstimated ? '最近速度（估算）' : '最近速度', speedText(data.speed))
    renderChart(card, data)
    const share = cacheShare(data)
    row(card, '最近请求缓存命中率', share === null ? '—' : percent(share, 1))
    const cache = data.sessionCache
    row(card, '会话累计缓存命中率', cache ? percent(cache.cached, cache.input) : '—')
    const latency = Number.isFinite(data.ttftMs) ? (data.ttftMs / 1000).toFixed(2) + ' 秒' : '—'
    row(card, '首 Token 延迟', latency)
    const details = append(card, 'details', 'meter-details meter-separated')
    details.dataset.detail = 'session'
    append(details, 'summary', 'meter-row', '更多统计')
    row(details, '最近请求输入', formatTokens(data.input))
    row(details, '最近请求输出', formatTokens(data.output))
    row(details, '有效请求累计输入', formatTokens(cache?.input))
    row(details, '累计缓存复用', formatTokens(cache?.cached))
    append(details, 'p', 'meter-note', '累计命中率等于累计缓存复用量除以累计输入量，仅计入缓存数据完整且有效的请求。')
    if (data.speedEstimated) {
      append(details, 'p', 'meter-note', '日志缺少消息 Token 数。最近速度按助手正文分词结果和生成时长估算，不计入平均值、峰值或趋势图。')
    } else {
      append(details, 'p', 'meter-note', '速度按已完成的助手消息正文计算，忽略生成不足 250 毫秒的消息。平均值按生成时长加权，峰值取单条消息的最高均速。消息和请求分别采样。')
    }
  }

  function windowName(minutes) {
    if (minutes === 7 * dayMinutes) return '每周'
    if (minutes % dayMinutes === 0) return minutes / dayMinutes + ' 天'
    if (minutes % 60 === 0) return minutes / 60 + ' 小时'
    return minutes + ' 分钟'
  }

  function remainingTime(minutes) {
    if (minutes >= dayMinutes) return Math.floor(minutes / dayMinutes) + ' 天 ' + Math.floor(minutes % dayMinutes / 60) + ' 小时'
    if (minutes >= 60) return Math.floor(minutes / 60) + ' 小时 ' + minutes % 60 + ' 分'
    return minutes + ' 分钟'
  }

  function renderQuota(card, data) {
    const heading = append(card, 'div', 'meter-row meter-muted')
    append(heading, 'span', '', '账号额度')
    const refresh = append(heading, 'button', 'meter-refresh')
    refresh.type = 'button'
    refresh.title = data.remote ? '重新读取远程额度记录' : '重新读取本地额度记录'
    refresh.setAttribute('aria-label', refresh.title)
    const icon = svgElement(refresh, 'svg', { width: 15, height: 15, viewBox: '0 0 24 24' })
    svgElement(icon, 'path', {
      d: 'M20 5v6h-6 M20 11a8 8 0 1 0-1 5',
      stroke: 'currentColor', 'stroke-width': 2, fill: 'none', 'stroke-linecap': 'round', 'stroke-linejoin': 'round'
    })
    refresh.addEventListener('click', () => card.parentElement.dispatchEvent(new Event('refresh')))
    const content = append(card, 'div', 'meter-separated')
    const provider = append(content, 'div', 'meter-row meter-heading')
    append(provider, 'strong', 'meter-provider', 'Codex')
    append(provider, 'span', 'meter-value', '剩余额度')
    if (!data.quotas.length) {
      append(content, 'p', 'meter-note', data.remote ? '当前远程会话暂无可用的额度记录。' : '暂无可用的额度记录。')
      return
    }
    const source = data.selected ? '本会话最近记录' : '本机最近记录'
    for (const quota of data.quotas) {
      const minutes = Number.isFinite(quota.resetsAt) ? Math.ceil((quota.resetsAt * 1000 - Date.now()) / 60000) : null
      const expired = minutes !== null && minutes <= 0
      const remaining = Math.max(0, 100 - quota.usedPercent)
      const line = append(content, 'div', 'meter-row meter-quota')
      append(line, 'span', '', windowName(quota.minutes))
      if (expired) {
        append(line, 'span', 'meter-muted', '已过重置时间，等待新记录')
      } else {
        if (minutes !== null) append(line, 'span', 'meter-muted', remainingTime(minutes) + '后重置')
        append(line, 'strong', 'meter-value', Number(remaining.toFixed(1)) + '%')
        const bar = append(content, 'div', 'meter-bar')
        barSegment(bar, 'blue', remaining / 100)
        if (minutes > 0 && minutes < quota.minutes) {
          const pace = minutes / quota.minutes
          const tick = append(bar, 'span', 'meter-tick')
          tick.style.left = percent(pace, 1)
          const baseline = '按均匀用量应剩 ' + Math.round(pace * 100) + '%'
          const daily = minutes >= dayMinutes ? ' · 日均可用 ' + (remaining * dayMinutes / minutes).toFixed(1) + '%' : ''
          append(content, 'p', 'meter-note', baseline + daily)
        }
      }
      append(content, 'p', 'meter-note', source + ' · ' + sampleTime.format(quota.at))
    }
  }

  const renderers = { context: renderContext, session: renderSession, quota: renderQuota }
  globalThis.renderMeterCard = (container, kind, data) => {
    const previous = container.querySelector('.meter-card')
    const card = document.createElement('section')
    card.className = 'meter-card'
    card.dataset.kind = kind
    card.dataset.thread = data.selected || ''
    renderers[kind](card, data)
    if (previous?.dataset.kind === kind && previous.dataset.thread === card.dataset.thread) {
      for (const details of previous.querySelectorAll('details[open]')) {
        const current = card.querySelector('details[data-detail="' + details.dataset.detail + '"]')
        if (current) current.open = true
      }
    }
    container.replaceChildren(card)
  }
})()
