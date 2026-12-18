(() => {
  const dayMinutes = 24 * 60
  const rankLimit = 3

  function cardText(language) {
    const english = language === 'en'
    const pick = (chinese, translation) => english ? translation : chinese
    const sampleTime = new Intl.DateTimeFormat(language, {
      month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23'
    })
    return {
      language,
      pick,
      sampleTime,
      categories: [
        {
          key: 'messages', color: 'blue', label: pick('消息', 'Messages'),
          detail: pick('用户与助手的可见消息正文。', 'Visible user and assistant messages.')
        },
        {
          key: 'instructions', color: 'orange', label: pick('系统提示', 'Instructions'),
          detail: pick(
            '可见的系统、开发者指令和环境信息。',
            'Visible system and developer instructions and environment details.'
          )
        },
        {
          key: 'tools', color: 'teal', label: pick('工具定义', 'Tool definitions'),
          detail: pick('日志中记录的工具说明和参数定义。', 'Tool descriptions and parameter definitions in the log.')
        },
        {
          key: 'agents', color: 'purple', label: 'AGENTS.md',
          detail: pick('会话载入的 AGENTS.md 项目指令。', 'Project instructions loaded from AGENTS.md.')
        },
        {
          key: 'skills', color: 'brown', label: pick('技能', 'Skills'),
          detail: pick('会话载入的技能清单和说明。', 'Skill names and descriptions loaded for this session.')
        },
        {
          key: 'calls', color: 'indigo', label: pick('工具调用', 'Tool calls'),
          detail: pick('调用工具时使用的名称、参数和输入。', 'Tool names, arguments and inputs.')
        },
        {
          key: 'results', color: 'slate', label: pick('工具输出', 'Tool output'),
          detail: pick('工具返回的可见文本，包含读取的文件内容。', 'Visible tool output, including file contents.')
        }
      ],
      groupLabels: {
        user: pick('用户消息', 'User messages'),
        assistant: pick('助手回复', 'Assistant replies'),
        unclassified: pick('未分类', 'Unclassified')
      }
    }
  }

  const chineseText = cardText('zh-CN')
  const englishText = cardText('en')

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

  function renderBreakdown(details, groups, total, {pick, groupLabels}) {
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
      let label = pick('其余 ' + rest.length + ' 项', 'Other (' + rest.length + ')')
      if (rest.includes('unclassified')) label += pick('（含未分类）', ' incl. unclassified')
      addGroup(label, remaining)
    }
  }

  function tokenRow(parent, item, tokens, total, {rank, groups, text} = {}) {
    let line
    if (item.detail) {
      const details = append(parent, 'details', 'meter-details')
      details.dataset.detail = item.key
      line = append(details, 'summary', 'meter-row')
      if (groups) renderBreakdown(details, groups, tokens, text)
      const amount = formatTokens(tokens)
      const estimate = text.pick('估算约 ' + amount + ' Token。', ' Estimated at ' + amount + ' tokens.')
      append(details, 'p', 'meter-note', item.detail + estimate)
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

  function renderWindowHistory(card, data, {pick, sampleTime}) {
    const history = append(card, 'div', 'meter-history')
    const delta = append(history, 'span', '', pick('较上次 ', 'Change '))
    append(delta, 'strong', '', formatTokens(data.contextDelta, {showSign: true}))
    delta.title = pick(
      '相邻两次同容量记录的 Token 净变化，压缩后重新计算。',
      'Net change since the last reading with this context limit. Resets after compaction.'
    )
    if (!data.compactionCount) return
    let summary = pick('压缩 ' + data.compactionCount + ' 次', 'Compactions ' + data.compactionCount)
    if (Number.isFinite(data.lastCompactedAt)) {
      summary += pick(' · 最近 ', ' · Last ') + sampleTime.format(data.lastCompactedAt)
    }
    append(history, 'span', '', summary)
  }

  function renderContext(card, data, text) {
    const {pick, categories} = text
    const measurement = data.limit ? pick('总量实测 · 分类估算', 'Measured total · Estimated split') : ''
    const heading = row(card, pick('上下文窗口', 'Context window'), measurement)
    heading.classList.add('meter-heading')
    if (!data.limit) {
      renderWindowHistory(card, data, text)
      append(card, 'p', 'meter-note', pick(
        '正在等待当前窗口的首次用量记录。',
        'Waiting for the first usage record for this window.'
      ))
      return
    }
    const usage = append(card, 'div', 'meter-row')
    append(usage, 'strong', 'meter-title', pick('已使用 ', 'Used ') + percent(data.used, data.limit))
    append(usage, 'span', 'meter-muted', formatTokens(data.used) + ' / ' + formatTokens(data.limit))
    const bar = append(card, 'div', 'meter-bar')
    if (Object.keys(data.categories).length === 0) {
      barSegment(bar, 'blue', data.used / data.limit)
      renderWindowHistory(card, data, text)
      append(card, 'p', 'meter-note', pick('正在估算分类用量…', 'Estimating usage by category…'))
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
    renderWindowHistory(card, data, text)
    for (const [index, item] of visible.entries()) {
      tokenRow(card, item, data.categories[item.key], data.limit, {
        rank: index + 1,
        groups: data.breakdown[item.key],
        text
      })
    }
    tokenRow(card, { label: pick('剩余空间', 'Available'), color: 'empty' }, Math.max(0, data.limit - data.used), data.limit)
    if (estimate > data.used) {
      append(card, 'p', 'meter-note', pick(
        '分类估算合计高于实测，用量条仅显示实测值。',
        'Estimates exceed measured usage. The bar shows the measured total only.'
      ))
    } else if (estimate < data.used) {
      append(card, 'p', 'meter-note', pick(
        '浅蓝为实测与估算的差额，占比按总窗口计算。',
        'Light blue is the gap. Shares use the full window.'
      ))
    }
    const cache = append(card, 'div', 'meter-separated meter-cache')
    const share = cacheShare(data)
    if (share === null) {
      append(cache, 'p', 'meter-note', pick(
        '本次用量记录未提供可用的缓存明细。',
        'This request has no usable cache data.'
      ))
      return
    }
    const cacheBar = append(cache, 'div', 'meter-bar')
    barSegment(cacheBar, 'blue', share)
    barSegment(cacheBar, 'orange', 1 - share)
    tokenRow(cache, { label: pick('缓存复用输入', 'Cached input'), color: 'blue' }, data.cached, data.input)
    tokenRow(cache, { label: pick('本次新增输入', 'New input'), color: 'orange' }, data.input - data.cached, data.input)
  }

  function svgElement(parent, tag, attributes) {
    const element = document.createElementNS('http://www.w3.org/2000/svg', tag)
    for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value)
    parent.append(element)
    return element
  }

  function renderChart(card, data, {pick, language}) {
    const samples = [...data.speeds, ...data.hits]
    if (!samples.length) return
    const plot = append(card, 'div', 'meter-plot')
    const header = append(plot, 'div', 'meter-chart-header')
    const caption = pick('近期吞吐与缓存', 'Speed and cache')
    const messages = data.speeds.length === 1 ? '1 message' : data.speeds.length + ' messages'
    const requests = data.hits.length === 1 ? '1 request' : data.hits.length + ' requests'
    const count = pick(
      '速度 ' + data.speeds.length + ' 条 · 缓存 ' + data.hits.length + ' 次',
      messages + ' · ' + requests
    )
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
    if (data.speeds.length) append(legend, 'span', 'meter-series speed', pick('速度 (tok/s)', 'Speed (tok/s)'))
    if (data.hits.length) append(legend, 'span', 'meter-series hit', pick('缓存命中率 (%)', 'Cache hits (%)'))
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
      const time = new Date(record.at).toLocaleTimeString(language, {hourCycle: 'h23'})
      title.className = 'meter-series ' + kind
      readout.className = 'meter-sample'
      if (kind === 'speed') {
        title.textContent = pick('消息完成 · ', 'Completed · ') + time
        readout.textContent = speedText(record.value)
        const duration = record.durationMs / 1000
        durationOrInput.textContent = pick('生成 ' + duration + ' 秒', 'Generation ' + duration + 's')
        outputOrReuse.textContent = pick('输出 ', 'Output ') + formatTokens(record.output)
      } else {
        title.textContent = pick('模型请求 · ', 'Request · ') + time
        readout.textContent = pick('命中 ', 'Cache hit ') + record.value.toFixed(1) + '%'
        durationOrInput.textContent = pick('输入 ', 'Input ') + formatTokens(record.input)
        outputOrReuse.textContent = pick('复用 ', 'Cached ') + formatTokens(record.cached)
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

  function renderSession(card, data, text) {
    const {pick} = text
    const measurement = pick('速度按已完成消息统计', 'Speed from completed messages')
    row(card, pick('会话统计', 'Session stats'), measurement).classList.add('meter-heading')
    row(card, pick('轮次 / 模型请求', 'Turns / model requests'), (data.turns ?? '—') + ' / ' + (data.steps ?? '—'))
    const model = data.model === '未知模型' ? pick('未知模型', 'Unknown model') : data.model
    row(card, pick('实际模型', 'Model'), model || '—')
    row(card, pick('累计 Token', 'Total tokens'), formatTokens(data.totalTokens))
    row(card, pick('平均速度', 'Average speed'), speedText(data.averageSpeed))
    row(card, pick('峰值速度', 'Peak speed'), speedText(data.peakSpeed))
    const recentSpeed = data.speedEstimated
      ? pick('最近速度（估算）', 'Latest speed (est.)')
      : pick('最近速度', 'Latest speed')
    row(card, recentSpeed, speedText(data.speed))
    renderChart(card, data, text)
    const share = cacheShare(data)
    row(card, pick('最近请求缓存命中率', 'Cache hit rate · Latest'), share === null ? '—' : percent(share, 1))
    const cache = data.sessionCache
    row(card, pick('会话累计缓存命中率', 'Cache hit rate · Session'), cache ? percent(cache.cached, cache.input) : '—')
    const latency = Number.isFinite(data.ttftMs) ? (data.ttftMs / 1000).toFixed(2) + pick(' 秒', 's') : '—'
    row(card, pick('首 Token 延迟', 'Time to first token'), latency)
    const details = append(card, 'details', 'meter-details meter-separated')
    details.dataset.detail = 'session'
    append(details, 'summary', 'meter-row', pick('更多统计', 'More stats'))
    row(details, pick('最近请求输入', 'Latest input'), formatTokens(data.input))
    row(details, pick('最近请求输出', 'Latest output'), formatTokens(data.output))
    row(details, pick('有效请求累计输入', 'Eligible input'), formatTokens(cache?.input))
    row(details, pick('累计缓存复用', 'Total cached input'), formatTokens(cache?.cached))
    append(details, 'p', 'meter-note', pick(
      '累计命中率等于累计缓存复用量除以累计输入量，仅计入缓存数据完整且有效的请求。',
      'The session hit rate divides cached input by total input across requests with valid cache data.'
    ))
    if (data.speedEstimated) {
      append(details, 'p', 'meter-note', pick(
        '日志缺少消息 Token 数。最近速度按助手正文分词结果和生成时长估算，不计入平均值、峰值或趋势图。',
        'The log lacks a token count. The latest speed is estimated from the reply text and generation time. Estimates are excluded from averages, peaks and charts.'
      ))
    } else {
      append(details, 'p', 'meter-note', pick(
        '速度按已完成的助手消息正文计算，忽略生成不足 250 毫秒的消息。平均值按生成时长加权，峰值取单条消息的最高均速。消息和请求分别采样。',
        'Speed uses completed replies that took at least 250 ms. The average is weighted by generation time. Peak speed is the highest single-reply average. Messages and requests are sampled separately.'
      ))
    }
  }

  function windowName(minutes, pick) {
    if (minutes === 7 * dayMinutes) return pick('每周', 'Weekly')
    if (minutes % dayMinutes === 0) return minutes / dayMinutes + pick(' 天', 'd')
    if (minutes % 60 === 0) return minutes / 60 + pick(' 小时', 'h')
    return minutes + pick(' 分钟', 'm')
  }

  function remainingTime(minutes, pick) {
    const hours = Math.floor(minutes / 60)
    if (minutes >= dayMinutes) {
      const days = Math.floor(minutes / dayMinutes)
      return pick(days + ' 天 ' + hours % 24 + ' 小时后重置', 'Resets in ' + days + 'd ' + hours % 24 + 'h')
    }
    if (minutes >= 60) {
      return pick(hours + ' 小时 ' + minutes % 60 + ' 分后重置', 'Resets in ' + hours + 'h ' + minutes % 60 + 'm')
    }
    return pick(minutes + ' 分钟后重置', 'Resets in ' + minutes + 'm')
  }

  function renderQuota(card, data, {pick, sampleTime}) {
    const heading = append(card, 'div', 'meter-row meter-muted')
    append(heading, 'span', '', pick('账号额度', 'Account quota'))
    const refresh = append(heading, 'button', 'meter-refresh')
    refresh.type = 'button'
    refresh.title = data.remote
      ? pick('重新读取远程额度记录', 'Refresh remote quota')
      : pick('重新读取本地额度记录', 'Refresh local quota')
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
    append(provider, 'span', 'meter-value', pick('剩余额度', 'Remaining'))
    if (!data.quotas.length) {
      const message = data.remote
        ? pick('当前远程会话暂无可用的额度记录。', 'No quota recorded for this remote session.')
        : pick('暂无可用的额度记录。', 'No quota recorded yet.')
      append(content, 'p', 'meter-note', message)
      return
    }
    const source = data.selected
      ? pick('本会话最近记录', 'Latest in this session')
      : pick('本机最近记录', 'Latest on this Mac')
    for (const quota of data.quotas) {
      const minutes = Number.isFinite(quota.resetsAt) ? Math.ceil((quota.resetsAt * 1000 - Date.now()) / 60000) : null
      const expired = minutes !== null && minutes <= 0
      const remaining = Math.max(0, 100 - quota.usedPercent)
      const line = append(content, 'div', 'meter-row meter-quota')
      append(line, 'span', '', windowName(quota.minutes, pick))
      if (expired) {
        append(line, 'span', 'meter-muted', pick('已过重置时间，等待新记录', 'Reset passed. Waiting for a new record.'))
      } else {
        if (minutes !== null) {
          append(line, 'span', 'meter-muted', remainingTime(minutes, pick))
        }
        append(line, 'strong', 'meter-value', Number(remaining.toFixed(1)) + '%')
        const bar = append(content, 'div', 'meter-bar')
        barSegment(bar, 'blue', remaining / 100)
        if (minutes > 0 && minutes < quota.minutes) {
          const pace = minutes / quota.minutes
          const tick = append(bar, 'span', 'meter-tick')
          tick.style.left = percent(pace, 1)
          const onPace = Math.round(pace * 100) + '%'
          let note = pick('按均匀用量应剩 ' + onPace, 'Steady pace · ' + onPace + ' left')
          if (minutes >= dayMinutes) {
            const daily = (remaining * dayMinutes / minutes).toFixed(1) + '%'
            note += pick(' · 日均可用 ' + daily, ' · ' + daily + ' available per day')
          }
          append(content, 'p', 'meter-note', note)
        }
      }
      append(content, 'p', 'meter-note', source + ' · ' + sampleTime.format(quota.at))
    }
  }

  const renderers = { context: renderContext, session: renderSession, quota: renderQuota }
  globalThis.renderMeterCard = (container, kind, data, preferences = {}) => {
    const previous = container.querySelector('.meter-card')
    const card = document.createElement('section')
    card.className = 'meter-card'
    card.dataset.kind = kind
    card.dataset.thread = data.selected || ''
    const text = preferences.language === 'en' ? englishText : chineseText
    card.lang = text.language
    renderers[kind](card, data, text)
    if (previous?.dataset.kind === kind && previous.dataset.thread === card.dataset.thread) {
      for (const details of previous.querySelectorAll('details[open]')) {
        const current = card.querySelector('details[data-detail="' + details.dataset.detail + '"]')
        if (current) current.open = true
      }
    }
    container.replaceChildren(card)
  }
})()
