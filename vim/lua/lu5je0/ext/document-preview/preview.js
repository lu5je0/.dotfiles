import { prepareDiagrams, renderDiagrams } from './diagrams.js'

const content = document.querySelector('main')
const capture = new URLSearchParams(location.search).has('capture')
document.documentElement.toggleAttribute('data-capture', capture)
const markdown = window.markdownit({ linkify: true })
  .use(window.markdownitFootnote)
  .use(window.markdownitTaskLists)

markdown.core.ruler.push('source-lines', state => {
  for (const token of state.tokens) {
    if (token.map) token.attrSet('data-source-lines', [token.map[0] + 1, token.map[1]].join('-'))
  }
})

let revision = 0
let blocks = []
let view = { topline: 1, center: 1, bottom: false }
let assetsReady = Promise.resolve()

function follow({ topline, center, bottom }, behavior = 'instant') {
  if (bottom) {
    window.scrollTo({ top: document.scrollingElement.scrollHeight, behavior })
    return
  }
  const block = topline > 1 && blocks.findLast(block => block.start <= center)
  if (!block) {
    window.scrollTo({ top: 0, behavior })
    return
  }
  const rect = block.element.getBoundingClientRect()
  const fraction = Math.min(1, (center - block.start) / (block.end - block.start + 1))
  window.scrollTo({ top: window.scrollY + rect.top + fraction * rect.height - window.innerHeight / 2, behavior })
}

function updatePreview(data) {
  if (revision === data.revision) return
  document.title = data.title
  view = { topline: data.topline, center: data.center, bottom: data.bottom }
  const fragment = document.createElement('template')
  if (data.filetype === 'markdown') fragment.innerHTML = markdown.render(data.source)
  for (const element of fragment.content.querySelectorAll('a[href], img[src]')) {
    const attribute = element.tagName === 'A' ? 'href' : 'src'
    const value = element.getAttribute(attribute)
    if (!value || value.startsWith('#') || /^(?:[a-z][a-z\d+.-]*:|\/\/)/i.test(value)) continue
    const [path, hash] = value.split('#', 2)
    const asset = './asset?path=' + encodeURIComponent(path.split('?')[0])
    element.setAttribute(attribute, hash === undefined ? asset : asset + '#' + hash)
  }
  const ids = new Set()
  for (const heading of fragment.content.querySelectorAll('h1, h2, h3, h4, h5, h6')) {
    const slug = heading.textContent.trim().toLowerCase().replace(/[^\p{L}\p{M}\p{N}\s_-]/gu, '').replace(/\s+/g, '-')
    if (!slug) continue
    let id = slug
    for (let occurrence = 1; ids.has(id); occurrence++) id = slug + '-' + occurrence
    heading.id = id
    ids.add(id)
  }
  const diagrams = prepareDiagrams(fragment.content, data)
  content.replaceChildren(fragment.content)
  const sourceBlocks = content.querySelectorAll(':is(h1, h2, h3, h4, h5, h6, p, li, tr, pre, pre > code, blockquote, hr, figure)[data-source-lines]')
  blocks = Array.from(sourceBlocks, element => {
    const [start, end] = element.dataset.sourceLines.split('-').map(Number)
    return { element: element.tagName === 'CODE' ? element.parentElement : element, start, end: Math.max(start, end) }
  }).sort((left, right) => left.start - right.start)
  if (revision === 0 && location.hash) {
    const anchor = Array.from(content.querySelectorAll('[id]')).find(element => '#' + encodeURIComponent(element.id) === location.hash)
    anchor?.scrollIntoView()
  } else if (revision === 0 || view.bottom) {
    follow(view)
  }
  revision = data.revision
  const images = Array.from(content.querySelectorAll('img'), img => img.decode().catch(() => {}))
  assetsReady = Promise.all([renderDiagrams(diagrams), document.fonts.ready, ...images]).then(() => {
    if (view.bottom && revision === data.revision) follow(view)
  })
}

function showStopped() {
  content.textContent = 'Preview stopped.'
  revision = 0
  blocks = []
}

const events = new EventSource('./events')
events.onmessage = event => updatePreview(JSON.parse(event.data))
events.addEventListener('scroll', event => {
  view = JSON.parse(event.data)
  if (revision !== 0) follow(view, capture ? 'instant' : 'smooth')
})
events.onerror = showStopped
events.addEventListener('stop', () => {
  events.close()
  showStopped()
})

if (capture) {
  const delay = milliseconds => new Promise(resolve => setTimeout(resolve, milliseconds))
  window.previewFrame = async (expected, requestedView) => {
    const deadline = performance.now() + 2500
    while (revision < expected && performance.now() < deadline) await delay(20)
    if (revision < expected) throw new Error('预览内容更新超时')
    await Promise.race([assetsReady, delay(1500)])
    follow(requestedView)
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
    return revision
  }
  window.maskPreviewFrame = async (png, masks) => {
    const image = new Image()
    image.src = 'data:image/png;base64,' + png
    await image.decode()
    const canvas = document.createElement('canvas')
    canvas.width = image.naturalWidth
    canvas.height = image.naturalHeight
    const context = canvas.getContext('2d')
    context.drawImage(image, 0, 0)
    for (const [left, top, right, bottom] of masks) {
      const x = Math.round(left * canvas.width)
      const y = Math.round(top * canvas.height)
      context.clearRect(x, y, Math.round(right * canvas.width) - x, Math.round(bottom * canvas.height) - y)
    }
    return canvas.toDataURL('image/png').split(',')[1]
  }
}
