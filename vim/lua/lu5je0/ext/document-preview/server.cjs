const { randomBytes } = require('node:crypto')
const { createReadStream, readFileSync } = require('node:fs')
const { readFile, realpath, stat } = require('node:fs/promises')
const { createServer } = require('node:http')
const { extname, isAbsolute, join, relative, resolve, sep } = require('node:path')
const { createInterface } = require('node:readline')
const { gunzipSync } = require('node:zlib')

const host = '127.0.0.1'
const prefix = `/${randomBytes(16).toString('hex')}/`
const page = readFileSync(join(__dirname, 'preview.html'))
const clients = new Set()
let root
let preview
let view = { topline: 1, center: 1, bottom: false }

function previewEvent() {
  return `data: ${JSON.stringify({ ...preview, ...view })}\n\n`
}

const clientScripts = new Set(['preview.js', 'diagrams.js'])
const vendorScripts = new Set([
  'markdown-it.js', 'markdown-it-footnote.js', 'markdown-it-task-lists.js',
  'plantuml.js', 'viz-global.js', 'themes.js', 'openiconic.js', 'emoji.js',
])

async function serveScript(name, request, response) {
  try {
    const compressed = vendorScripts.has(name)
    const file = compressed ? join('vendor', name + '.gz') : name
    let source = await readFile(join(__dirname, file))
    if (compressed && request.headers['accept-encoding']?.includes('gzip')) {
      response.setHeader('Content-Encoding', 'gzip')
    } else if (compressed) {
      source = gunzipSync(source)
    }
    response.setHeader('Vary', 'Accept-Encoding')
    response.setHeader('Content-Type', 'text/javascript; charset=utf-8')
    response.setHeader('Cache-Control', 'private, max-age=86400')
    response.end(source)
  } catch {
    response.writeHead(404).end()
  }
}

const imageTypes = {
  '.avif': 'image/avif',
  '.bmp': 'image/bmp',
  '.gif': 'image/gif',
  '.ico': 'image/x-icon',
  '.jpeg': 'image/jpeg',
  '.jpg': 'image/jpeg',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.webp': 'image/webp',
}

async function serveAsset(filename, directory, response) {
  try {
    const base = await realpath(directory)
    const asset = await realpath(resolve(base, decodeURIComponent(filename)))
    const path = relative(base, asset)
    if (path === '..' || path.startsWith('..' + sep) || isAbsolute(path) || !(await stat(asset)).isFile()) {
      throw new Error('File is outside the preview directory or is unavailable')
    }

    const type = imageTypes[extname(asset).toLowerCase()]
    response.setHeader('Content-Type', type || 'application/octet-stream')
    response.setHeader('Content-Security-Policy', "sandbox; default-src 'none'")
    if (!type) response.setHeader('Content-Disposition', 'attachment')

    const stream = createReadStream(asset)
    response.on('close', () => stream.destroy())
    stream.on('error', () => {
      if (response.headersSent) response.destroy()
      else response.writeHead(404).end()
    })
    stream.pipe(response)
  } catch {
    response.writeHead(404).end()
  }
}

const server = createServer((request, response) => {
  response.setHeader('Cache-Control', 'no-store')
  response.setHeader('X-Content-Type-Options', 'nosniff')
  response.setHeader('Referrer-Policy', 'no-referrer')

  if (request.method !== 'GET' || request.headers.host !== `${host}:${server.address()?.port}` || !request.url?.startsWith(prefix)) {
    response.writeHead(404).end()
    return
  }

  const url = new URL('http://' + host + request.url)
  const name = url.pathname.slice(prefix.length)
  if (url.pathname === prefix) {
    response.setHeader('Content-Type', 'text/html; charset=utf-8')
    response.setHeader('Content-Security-Policy', "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; img-src 'self' data: http: https:; connect-src 'self'; frame-ancestors 'none'")
    response.end(page)
  } else if (url.pathname.startsWith(prefix) && (clientScripts.has(name) || vendorScripts.has(name))) {
    serveScript(name, request, response)
  } else if (url.pathname === prefix + 'events') {
    response.setHeader('Content-Type', 'text/event-stream; charset=utf-8')
    response.flushHeaders()
    clients.add(response)
    response.on('close', () => clients.delete(response))
    if (preview) response.write(previewEvent())
  } else if (url.pathname === prefix + 'asset' && url.searchParams.has('path') && root) {
    serveAsset(url.searchParams.get('path'), root, response)
  } else {
    response.writeHead(404).end()
  }
})

const input = createInterface({ input: process.stdin })
input.on('line', line => {
  const { root: sourceDirectory, topline, center, bottom, ...data } = JSON.parse(line)
  let update
  if (topline !== undefined) {
    view = { topline, center, bottom }
    update = `event: scroll\ndata: ${JSON.stringify(view)}\n\n`
  } else {
    root = sourceDirectory
    preview = data
    update = previewEvent()
  }
  for (const client of clients) client.write(update)
})
input.on('close', () => {
  for (const client of clients) client.end('event: stop\ndata: {}\n\n')
  server.close()
})

server.on('error', error => {
  console.error(error.message)
  process.exitCode = 1
  input.close()
  process.stdin.destroy()
})
server.listen(0, host, () => {
  console.log(`http://${host}:${server.address().port}${prefix}`)
})
