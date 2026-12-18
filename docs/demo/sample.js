// This page exercises the UI using synthetic data only.
const sampledAt = new Date(2026, 0, 5, 10, 30).getTime()
const minute = 60_000

const speeds = [62, 69, 60, 34, 42, 79, 91, 65, 27, 44, 66, 70, 85, 73].map((value, index, values) => {
  const seconds = 2 + index % 4
  return {
    at: sampledAt - (values.length - index - 1) * minute - 12000,
    value,
    durationMs: seconds * 1000,
    output: value * seconds
  }
})
const hits = [94, 96, 95, 96, 96, 93, 94, 48, 90, 93, 94, 96, 95, 96].map((value, index, values) => {
  const input = 159000 - (values.length - index - 1) * 1000
  return {
    at: sampledAt - (values.length - index - 1) * minute,
    value,
    input,
    cached: input * value / 100
  }
})
const snapshot = {
  selected: 'sample',
  model: document.getElementById('model').textContent,
  used: 160000,
  limit: 258400,
  input: 159000,
  cached: 152640,
  sessionCache: {input: 4200000, cached: 3847200},
  output: 1000,
  contextDelta: 8320,
  compactionCount: 2,
  lastCompactedAt: sampledAt - 12 * minute,
  breakdown: {
    messages: {user: 18000, assistant: 90000},
    calls: {exec_command: 3200, apply_patch: 2100, exec: 810},
    results: {exec_command: 12300, exec: 6200, apply_patch: 3100}
  },
  categories: {
    messages: 108000,
    instructions: 6120,
    tools: 9850,
    agents: 3440,
    skills: 2380,
    calls: 6110,
    results: 21600
  },
  turns: 12,
  steps: 86,
  totalTokens: 4265000,
  speeds,
  hits,
  speed: speeds.at(-1).value,
  peakSpeed: 91,
  averageSpeed: 62.8,
  ttftMs: 1840,
  quotas: [
    { minutes: 300, usedPercent: 12, resetsAt: Math.floor((Date.now() + 178 * minute) / 1000), at: sampledAt },
    { minutes: 10080, usedPercent: 26, resetsAt: Math.floor((Date.now() + 9000 * minute) / 1000), at: sampledAt }
  ]
}

globalThis.requestMeterSnapshot = message => {
  const { request } = JSON.parse(message)
  globalThis.receiveMeterSnapshot(request, snapshot)
}

async function stylesheet(name) {
  const response = await fetch('../../src/ui/' + name)
  if (!response.ok) throw new Error('Could not load ' + name)
  return response.text()
}

const language = new URLSearchParams(location.search).get('lang') === 'zh-CN' ? 'zh-CN' : 'en'
document.documentElement.lang = language
if (language === 'zh-CN') {
  document.title = 'Codex Pulse · 示例数据'
  document.querySelector('.effort').textContent = '高'
}
globalThis.installMeter(await stylesheet('composer.css'), await stylesheet('cards.css'), {
  context: true,
  session: true,
  quota: true,
  theme: 'system',
  refreshSeconds: 4,
  language
})
const initial = location.hash.slice(1)
if (initial) {
  const controls = document.querySelector('[data-codex-meters]').shadowRoot
  const button = Array.from(controls.querySelectorAll('button')).find(item => item.dataset.kind === initial)
  button.click()
}
