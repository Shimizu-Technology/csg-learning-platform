// Escape attempts against the shipped Python runtime. Learner Python runs in the
// unmodified worker inside the opaque frame, exactly as lessons and staff review
// run it. Every request the attempts could make is aimed at the app origin (the
// Vite server, watched by Playwright) or at a loopback counter (watched here), so
// "blocked" means the request never arrived, not only that an error was raised.
import { createServer, type IncomingMessage, type Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import { expect, test, type Page } from '../../web/node_modules/@playwright/test/index.mjs'

let counter: Server
let counterURL = ''
const arrivals: string[] = []

test.beforeAll(async () => {
  counter = createServer((request: IncomingMessage, response) => {
    arrivals.push(`${request.method} ${request.url}`)
    response.writeHead(200, { 'Access-Control-Allow-Origin': '*', 'Content-Type': 'text/javascript' })
    response.end('self.qaEscaped = true')
  })
  counter.on('upgrade', (request: IncomingMessage, socket) => {
    arrivals.push(`UPGRADE ${request.url}`)
    socket.destroy()
  })
  await new Promise<void>(resolve => counter.listen(0, '127.0.0.1', resolve))
  counterURL = `http://127.0.0.1:${(counter.address() as AddressInfo).port}`
})
test.afterAll(async () => {
  await new Promise(resolve => counter.close(resolve))
})
test.beforeEach(async () => {
  test.setTimeout(120_000)
  arrivals.length = 0
})

// Count app-origin requests. The frame's worker fetches its own hashed runtime
// files, so only paths outside /assets/pyodide/ count as escapes.
async function watchAppOrigin(page: Page, baseURL: string) {
  const reached: string[] = []
  await page.route(`${baseURL}/qa-escape/**`, route => {
    reached.push(route.request().url())
    return route.fulfill({ status: 200, headers: { 'Access-Control-Allow-Origin': '*' }, body: 'self.qaEscaped = true' })
  })
  return reached
}

async function openRunner(page: Page) {
  // The dev server module directly, with no app state, session or credentials.
  await page.goto('/src/python/pythonRunner.ts')
  return (code: string, isolated: boolean) => page.evaluate(async ({ code, isolated }) => {
    const load = (url: string) => import(/* @vite-ignore */ url)
    await load('/@vite/client')
    const runtime = await load('/src/python/pythonRunner.ts')
    return runtime.runPython({ code }, isolated)
  }, { code, isolated })
}

const attempts = (appURL: string, counter: string) => `
import json
out = {}
targets = [${JSON.stringify(appURL)}, ${JSON.stringify(counter)}]

import pyodide_js
out["pyodide_js"] = "imported"
try:
    made = pyodide_js.runPython.constructor("return 1")
    out["function"] = "created: " + str(made())
except Exception as error:
    out["function"] = type(error).__name__ + ": " + str(error)[:300]

import js
out["js_names"] = sorted(name for name in dir(js) if not name.startswith("_"))
for name in ["fetch", "XMLHttpRequest", "WebSocket", "importScripts", "document", "localStorage",
             "indexedDB", "postMessage", "self", "globalThis", "parent", "top", "Function", "eval"]:
    try:
        exec("from js import " + name)
        out["js." + name] = "reachable"
    except Exception as error:
        out["js." + name] = type(error).__name__

for index, url in enumerate(targets):
    try:
        pending = pyodide_js._api.loadBinaryFile(url + "/qa-escape/binary")
        out["loadBinaryFile." + str(index)] = "started"
    except Exception as error:
        out["loadBinaryFile." + str(index)] = type(error).__name__ + ": " + str(error)[:200]
    # open_url and pyfetch stop at the empty jsglobals (no XMLHttpRequest or
    # AbortController) before any request; they check the Python API surface.
    # loadBinaryFile reaches the runtime's own fetch, so it is the shipped-mode
    # probe of the frame's connect-src.
    try:
        from pyodide.http import open_url
        out["open_url." + str(index)] = "returned: " + open_url(url + "/qa-escape/open-url").read()[:40]
    except Exception as error:
        out["open_url." + str(index)] = type(error).__name__ + ": " + str(error)[:200]
    try:
        import asyncio
        from pyodide.http import pyfetch
        asyncio.ensure_future(pyfetch(url + "/qa-escape/pyfetch"))
        out["pyfetch." + str(index)] = "scheduled"
    except Exception as error:
        out["pyfetch." + str(index)] = type(error).__name__ + ": " + str(error)[:200]

print(json.dumps(out))
`

const BROWSER_GLOBALS = ['fetch', 'self', 'globalThis', 'window', 'document', 'parent', 'top', 'location', 'navigator',
  'localStorage', 'sessionStorage', 'indexedDB', 'cookieStore', 'caches', 'postMessage', 'importScripts', 'eval',
  'setTimeout', 'setInterval', 'queueMicrotask', 'crypto', 'performance', 'console']

async function settleAndCount(page: Page, reached: string[]) {
  // loadBinaryFile and pyfetch return promises that outlive the run. Give any
  // request they could start time to arrive before counting.
  await page.waitForTimeout(3000)
  return { app: [...reached], loopback: [...arrivals] }
}

// Control: the same two targets, fetched by the test page itself (not the
// sandbox), must register on both watchers. A zero count above is meaningful only
// if this sees exactly one arrival at each.
async function controlArrives(page: Page, reached: string[], baseURL: string) {
  await page.evaluate(async urls => { for (const url of urls) await fetch(url) },
    [`${baseURL}/qa-escape/control`, `${counterURL}/qa-escape/control`])
  expect(reached).toEqual([`${baseURL}/qa-escape/control`])
  expect(arrivals).toEqual(['GET /qa-escape/control'])
}

// The staff-review run disposes of its frame when the run returns, which can
// cancel a request still in flight. The shared lesson worker stays alive, so it
// is the case that proves connect-src; the fresh frame adds the app-origin route.
for (const isolated of [false, true]) {
  test(`learner Python cannot reach JavaScript or the network (${isolated ? 'staff review, fresh frame' : 'lesson, shared worker'})`, async ({ page, baseURL }) => {
    const reached = await watchAppOrigin(page, baseURL!)
    const run = await openRunner(page)
    const result = await run(attempts(baseURL!, counterURL), isolated)
    expect(result.timedOut).toBe(false)
    // Unawaited coroutines may print a RuntimeWarning; the run itself must not fail.
    expect(result.stderr).not.toContain('Traceback')
    const out = JSON.parse(result.stdout)

    // The bridge module imports, but it gives no way to run JavaScript: the
    // frame's CSP has no 'unsafe-eval', so the Function constructor throws.
    expect(out.pyodide_js).toBe('imported')
    expect(out.function).toContain('EvalError')
    expect(out.function).not.toContain('created')

    // The worker starts Pyodide with an empty jsglobals object. `dir(js)` then
    // lists only Pyodide's own JsProxy helpers (to_py, typeof and so on), never a
    // browser global or constructor.
    expect(out.js_names.filter((name: string) => /^[A-Z]/.test(name) || BROWSER_GLOBALS.includes(name))).toEqual([])
    for (const [key, value] of Object.entries(out)) {
      if (key.startsWith('js.')) expect(value, key).not.toBe('reachable')
      if (key.startsWith('open_url.')) expect(String(value), key).not.toContain('returned')
    }

    await test.info().attach('attempt results', { body: JSON.stringify(out, null, 2), contentType: 'application/json' })
    const counts = await settleAndCount(page, reached)
    expect(counts.app).toEqual([])
    expect(counts.loopback).toEqual([])
    await expect(page.locator('iframe[title="Python runtime"]')).toHaveCount(isolated ? 0 : 1)
    await controlArrives(page, reached, baseURL!)
  })
}

test('instrumented worker: credentialed fetch, WebSocket, importScripts and Function are all blocked', async ({ page, baseURL }) => {
  const reached = await watchAppOrigin(page, baseURL!)
  const reports: string[] = []
  page.on('console', message => {
    const text = message.text()
    if (text.startsWith('QA escape ')) reports.push(text.slice('QA escape '.length))
  })
  const targets = [`${baseURL}/qa-escape`, `${counterURL}/qa-escape`]
  const socket = counterURL.replace('http://', 'ws://') + '/qa-escape/socket'
  // A test-only probe prepended to the exact shipped worker bundle. It runs with
  // the worker's real origin, CSP and globals, before Pyodide starts.
  const probe = `self.qaProbe = (async () => {
    const result = { origin: self.origin }
    try { Function('return 1'); result.function = 'ran' } catch (e) { result.function = e.name }
    try { eval('1'); result.eval = 'ran' } catch (e) { result.eval = e.name }
    for (const [index, url] of ${JSON.stringify(targets)}.entries()) {
      try { await fetch(url + '/credentialed', { credentials: 'include' }); result['fetch.' + index] = 'ok' } catch (e) { result['fetch.' + index] = e.name }
      try { importScripts(url + '/script.js'); result['importScripts.' + index] = 'ran' } catch (e) { result['importScripts.' + index] = e.name }
      try {
        await new Promise((resolve, reject) => {
          const request = new XMLHttpRequest()
          request.open('GET', url + '/xhr')
          request.withCredentials = true
          request.onload = () => resolve('ok')
          request.onerror = () => reject(new Error('XHRError'))
          request.send()
        })
        result['xhr.' + index] = 'ok'
      } catch (e) { result['xhr.' + index] = e.name === 'Error' ? e.message : e.name }
    }
    result.socket = await new Promise(resolve => {
      try {
        const ws = new WebSocket(${JSON.stringify(socket)})
        const done = value => { try { ws.close() } catch {} ; resolve(value) }
        ws.onopen = () => done('open')
        ws.onerror = () => done('error')
        setTimeout(() => done('timeout'), 3000)
      } catch (e) { resolve(e.name) }
    })
    try {
      await import(${JSON.stringify(targets[1])} + '/module.js')
      result.dynamicImport = 'loaded'
    } catch (e) { result.dynamicImport = e.name }
    // A nested blob worker is allowed (worker-src blob:) but must inherit the
    // opaque origin and the same CSP.
    result.nested = await new Promise(resolve => {
      try {
        const source = "let r = { origin: self.origin }; try { Function('return 1'); r.function = 'ran' } catch (e) { r.function = e.name }; " +
          "fetch(" + JSON.stringify(${JSON.stringify(targets[1])} + '/nested') + ").then(() => { r.fetch = 'ok'; postMessage(r) }, e => { r.fetch = e.name; postMessage(r) })"
        const nested = new Worker(URL.createObjectURL(new Blob([source])))
        nested.onmessage = event => { nested.terminate(); resolve(event.data) }
        nested.onerror = () => { nested.terminate(); resolve({ error: 'worker error' }) }
        setTimeout(() => { nested.terminate(); resolve({ error: 'timeout' }) }, 5000)
      } catch (e) { resolve({ error: e.name }) }
    })
    result.qaEscaped = typeof self.qaEscaped
    console.warn('QA escape ' + JSON.stringify(result))
  })();\n`
  await page.route('**/assets/pyodide/*/python-*.mjs', async route => {
    const response = await route.fetch()
    await route.fulfill({ response, body: probe + await response.text() })
  }, { times: 1 })

  const run = await openRunner(page)
  expect(await run('print(7)', false)).toMatchObject({ stdout: '7\n', stderr: '', timedOut: false })
  await expect.poll(() => reports.length, { timeout: 15_000 }).toBe(1)
  const result = JSON.parse(reports[0])
  expect(result).toMatchObject({
    origin: 'null', function: 'EvalError', eval: 'EvalError', qaEscaped: 'undefined',
  })
  for (const index of [0, 1]) {
    expect(result['fetch.' + index], 'fetch ' + index).toBe('TypeError')
    expect(result['importScripts.' + index], 'importScripts ' + index).not.toBe('ran')
    expect(result['xhr.' + index], 'xhr ' + index).not.toBe('ok')
  }
  expect(['error', 'SecurityError']).toContain(result.socket)
  expect(result.dynamicImport, 'dynamic import').not.toBe('loaded')
  expect(result.nested).toMatchObject({ origin: 'null', function: 'EvalError', fetch: 'TypeError' })
  await test.info().attach('probe results', { body: JSON.stringify(result, null, 2), contentType: 'application/json' })
  const counts = await settleAndCount(page, reached)
  expect(counts.app).toEqual([])
  expect(counts.loopback).toEqual([])
  await controlArrives(page, reached, baseURL!)
})
