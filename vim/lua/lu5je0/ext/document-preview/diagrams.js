let engine
const rendered = new Map()

function loadEngine() {
  engine ??= (async () => {
    await new Promise((resolve, reject) => {
      const script = document.createElement('script')
      script.src = './viz-global.js'
      script.onload = resolve
      script.onerror = () => reject(new Error('无法加载 PlantUML 布局引擎'))
      document.head.append(script)
    })
    return import('./plantuml.js')
  })()
  return engine
}

globalThis.PLANTUML_FILE_LOADER = async (name, from, ok, error) => {
  try {
    const root = new URL('https://preview.invalid/')
    const file = new URL(name, new URL(from || '', root))
    if (file.origin !== root.origin) throw new Error('仅支持文档目录内的 PlantUML include')
    const path = file.pathname.slice(1)
    const result = await fetch('./asset?path=' + encodeURIComponent(path))
    if (!result.ok) throw new Error('找不到 PlantUML include 文件 ' + name)
    ok(path, await result.text())
  } catch (failure) {
    error(failure.message)
  }
}

function splitDiagrams(source, firstLine) {
  const lines = source.split(/\r?\n/)
  const diagrams = []
  for (let start = 0; start < lines.length; start++) {
    const kind = lines[start].match(/^\s*@start(\w+)\b/i)?.[1]
    if (!kind) continue
    let end = start + 1
    while (end < lines.length && lines[end].match(/^\s*@end(\w+)\b/i)?.[1]?.toLowerCase() !== kind.toLowerCase()) {
      end++
    }
    diagrams.push({
      lines: lines.slice(start, end + 1),
      range: [firstLine + start, firstLine + Math.min(end, lines.length - 1)],
    })
    start = end
  }
  if (diagrams.length) return diagrams
  return [{ lines: ['@startuml', ...lines, '@enduml'], range: [firstLine, firstLine + lines.length - 1] }]
}

export function prepareDiagrams(fragment, data) {
  const jobs = []
  function add(source, firstLine, append) {
    for (const { lines, range } of splitDiagrams(source, firstLine)) {
      const figure = document.createElement('figure')
      figure.className = 'plantuml'
      figure.dataset.sourceLines = range.join('-')
      const fallback = document.createElement('pre')
      fallback.textContent = lines.join('\n')
      figure.append(fallback)
      append(figure)
      jobs.push({ figure, lines })
    }
  }

  if (data.filetype === 'plantuml') {
    add(data.source, 1, figure => fragment.append(figure))
  } else {
    for (const code of fragment.querySelectorAll('pre > code:is(.language-plantuml, .language-puml, .language-plant-uml)')) {
      const pre = code.parentElement
      const [line] = (code.dataset.sourceLines || pre.dataset.sourceLines || '1').split('-').map(Number)
      add(code.textContent.trimEnd(), line + 1, figure => pre.before(figure))
      pre.remove()
    }
  }
  return jobs
}

export function renderDiagrams(jobs) {
  const sources = new Set(jobs.map(({ lines }) => lines.join('\n')))
  for (const key of rendered.keys()) {
    if (!sources.has(key)) rendered.delete(key)
  }
  return Promise.all(jobs.map(async ({ figure, lines }) => {
    const source = lines.join('\n')
    if (!rendered.has(source)) {
      rendered.set(source, loadEngine().then(({ renderToString }) => new Promise((resolve, reject) => {
        renderToString(lines, resolve, message => reject(new Error(message)))
      })))
    }
    try {
      const svg = await rendered.get(source)
      if (!figure.isConnected) return
      const image = new Image()
      image.alt = 'PlantUML'
      image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg)
      await image.decode()
      if (figure.isConnected) figure.replaceChildren(image)
    } catch (error) {
      if (!figure.isConnected) return
      const message = document.createElement('p')
      message.className = 'diagram-error'
      message.textContent = 'PlantUML 渲染失败：' + error.message
      figure.prepend(message)
    }
  }))
}
