const { spawn } = require('node:child_process')
const { writeFile } = require('node:fs/promises')
const { join } = require('node:path')
const { createInterface } = require('node:readline')
const { setTimeout: delay } = require('node:timers/promises')

const [browser, url, directory, ...flags] = process.argv.slice(2)
const input = createInterface({ input: process.stdin })
let chrome
let connect
let cachedFrame

async function startBrowser() {
  chrome = spawn(browser, [
    '--headless', '--remote-debugging-pipe', '--disable-dev-shm-usage', '--disable-background-networking',
    '--no-first-run', '--user-data-dir=' + join(directory, 'profile'), ...flags, 'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] })

  const pending = new Map()
  let id = 0
  let incoming = ''
  let stderr = ''
  let failure

  const fail = error => {
    failure = error
    for (const { reject, timer } of pending.values()) {
      clearTimeout(timer)
      reject(error)
    }
    pending.clear()
  }

  chrome.stderr.setEncoding('utf8').on('data', message => {
    stderr = (stderr + message).slice(-2000)
  })
  chrome.on('error', fail)
  chrome.on('exit', code => fail(new Error(stderr.trim() || 'Chromium 已退出（状态 ' + code + '）')))
  chrome.stdio[3].on('error', fail)
  chrome.stdio[4].setEncoding('utf8').on('data', data => {
    const lines = (incoming + data).split('\0')
    incoming = lines.pop()
    for (const line of lines) {
      const message = JSON.parse(line)
      const request = pending.get(message.id)
      if (!request) continue
      pending.delete(message.id)
      clearTimeout(request.timer)
      if (message.error) request.reject(new Error(message.error.message))
      else request.resolve(message.result)
    }
  })

  function send(method, params, sessionId) {
    if (failure) return Promise.reject(failure)
    return new Promise((resolve, reject) => {
      const request = ++id
      const timer = setTimeout(() => {
        pending.delete(request)
        reject(new Error('Chromium 请求超时 ' + method))
      }, 6000)
      pending.set(request, { resolve, reject, timer })
      chrome.stdio[3].write(JSON.stringify({ id: request, method, params, sessionId }) + '\0')
    })
  }

  const { targetInfos } = await send('Target.getTargets')
  const { targetId } = targetInfos.find(target => target.type === 'page')
  const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true })
  const page = (method, params) => send(method, params, sessionId)
  await page('Page.navigate', { url: url + '?capture=1' })

  async function evaluate(expression) {
    const { result, exceptionDetails } = await page('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true })
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description || exceptionDetails.text)
    return result.value
  }

  for (let i = 0; i < 100; i++) {
    if (await evaluate('typeof window.previewFrame === "function"')) return { page, evaluate }
    await delay(30)
  }
  throw new Error('Markdown 预览页面加载超时')
}

async function capture(frame) {
  connect ??= startBrowser()
  const { page, evaluate } = await connect
  const { width, height, deviceScaleFactor, revision, view, masks } = frame
  const key = JSON.stringify([width, height, deviceScaleFactor, revision, view.topline, view.center, view.bottom])
  if (cachedFrame?.key !== key) {
    await page('Emulation.setDeviceMetricsOverride', { width, height, mobile: false, deviceScaleFactor })
    await evaluate(`window.previewFrame(${JSON.stringify(revision)}, ${JSON.stringify(view)})`)
    const { data } = await page('Page.captureScreenshot', { format: 'png' })
    cachedFrame = { key, data }
  }
  let { data } = cachedFrame
  if (masks?.length) {
    data = await evaluate(`window.maskPreviewFrame(${JSON.stringify(data)}, ${JSON.stringify(masks)})`)
  }
  await writeFile(join(directory, 'frame.png'), Buffer.from(data, 'base64'))
}

;(async () => {
  try {
    for await (const line of input) {
      try {
        await capture(JSON.parse(line))
        console.log('{}')
      } catch (error) {
        console.log(JSON.stringify({ error: error.message }))
      }
    }
  } finally {
    chrome?.kill()
  }
})()
