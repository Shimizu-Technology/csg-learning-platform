import { fileURLToPath } from 'node:url'
import { buildSync } from '../../web/node_modules/esbuild/lib/main.js'
import { expect, test, type Page, type Locator } from '../../web/node_modules/@playwright/test/index.mjs'
import { checkedLifecycle } from './ownership.mjs'

const cohorts = process.env.QA_PYTHON_COHORTS
const session = process.env.DEV_LIFECYCLE_SESSION
if (!cohorts || !/^\d+(,\d+){3}$/.test(cohorts) || !session) throw new Error('Set QA_PYTHON_COHORTS and DEV_LIFECYCLE_SESSION.')
const [mixed, restricted, paired, alone] = cohorts.split(',')

test.beforeEach(async ({}, info) => {
  test.setTimeout(120_000)
  checkedLifecycle(session, 'claim', 'python-isolation-' + info.project.name)
})
test.afterEach(async ({ page }, info) => {
  await page.close()
  checkedLifecycle(session, 'release', 'python-isolation-' + info.project.name)
})

async function openBatch(page: Page, cohort: string, count: number) {
  await page.goto(`/admin/grading?cohort_id=${cohort}&qa_user=2`)
  await page.getByRole('button', { name: 'Batch review' }).click()
  const view = page.getByRole('region', { name: 'Batch review' })
  await expect(view.locator('[data-batch-submission]')).toHaveCount(count)
  return view
}

// The trusted test harness checks the actual worker environment. No test bridge
// or extra privileges ship with the worker. The API stand-in never leaves loopback.
function policyWorker() {
  const local = (path: string) => fileURLToPath(new URL(path, import.meta.url))
  return buildSync({
    entryPoints: [local('../../web/src/python/pythonRunner.worker.ts')],
    alias: { pyodide: local('./python-policy-loader.mjs') },
    write: false, bundle: true, platform: 'browser', format: 'iife', minify: true,
    external: ['node:*', 'ws'],
  }).outputFiles[0].text
}

type BatchProbe = { mode: 'shipped' | 'instrumented'; ready: Promise<void> }

async function observePolicy(page: Page, baseURL: string, batch?: BatchProbe) {
  const blocked = [baseURL + '/api/v1/qa-blocked', 'https://qa-api.invalid/qa-blocked']
  const reached: string[] = []
  for (const url of blocked) await page.route(url, route => {
    reached.push(url)
    return route.fulfill({ headers: { 'Access-Control-Allow-Origin': '*' }, body: 'unexpected' })
  })
  const reports: string[] = []
  page.on('console', message => {
    const text = message.text()
    if (text.startsWith('QA policy ')) reports.push(text.slice('QA policy '.length))
  })
  await page.route('**/assets/pyodide/*/python-*.mjs', async route => {
    await batch?.ready
    if (batch?.mode === 'shipped') return route.continue()
    const response = await route.fetch()
    expect(response.headers()['access-control-allow-origin']).toBe('*')
    const diagnostics = `self.reportPolicy = async () => {
      const result = {
        origin: self.origin, window: typeof window, parent: typeof parent,
        document: typeof document, cookies: typeof cookieStore, storage: typeof localStorage
      }
      try { Function('return 1') } catch (e) { result.dynamicCode = e.name }
      try { await new Promise((resolve, reject) => {
        const request = indexedDB.open('qa-isolation')
        request.onerror = () => reject(request.error)
        request.onsuccess = resolve
      }) } catch (e) { result.database = e.name }
      for (const url of ${JSON.stringify(blocked)}) {
        try { await fetch(url, { credentials: 'omit' }) } catch (e) { result[url] = e.name }
      }
      console.warn('QA policy ' + JSON.stringify(result))
    };\n`
    // Batch Review calls the diagnostic from Python via registerJsModule.
    // The standalone case runs it at boot alongside the exact shipped bundle.
    const script = batch ? policyWorker() : 'self.reportPolicy();\n' + await response.text()
    await route.fulfill({ response, body: diagnostics + script })
  }, { times: 1 })
  return async () => {
    if (batch?.mode === 'shipped') {
      expect(reports).toEqual([])
      expect(reached).toEqual([])
      return
    }
    await expect.poll(() => reports.length).toBe(1)
    expect(JSON.parse(reports[0])).toMatchObject({
      origin: 'null', window: 'undefined', parent: 'undefined', document: 'undefined',
      cookies: 'undefined', storage: 'undefined', dynamicCode: 'EvalError', database: 'SecurityError',
      [blocked[0]]: 'TypeError', [blocked[1]]: 'TypeError',
    })
    expect(reached).toEqual([])
  }
}

async function openRunner(page: Page) {
  // Use the dev server module directly, with no app state or credentials.
  await page.goto('/src/python/pythonRunner.ts')
  return (code: string, isolated = false, check?: string) => page.evaluate(async ({ code, isolated, check }) => {
    const load = (url: string) => import(/* @vite-ignore */ url)
    await load('/@vite/client')
    const runtime = await load('/src/python/pythonRunner.ts')
    return runtime.runPython({ code, check }, isolated)
  }, { code, isolated, check })
}

test('short exceptions, oversized exceptions and oversized assertions settle without timeouts', async ({ page }) => {
  const run = await openRunner(page)
  const short = await run('raise ValueError("small")')
  expect(short.timedOut).toBe(false)
  expect(short.stderr.trimEnd().endsWith('ValueError: small')).toBe(true)

  const oversized = 'raise ValueError("x" * 200001)'
  const large = await run(oversized)
  expect(large.timedOut).toBe(false)
  expect(large.stderr.includes('ValueError: xxx')).toBe(true)
  expect(large.stderr.length).toBe(200_000)
  expect(large.stderr.endsWith('…(truncated)')).toBe(true)

  const checked = await run(oversized, false, 'assert error is None, "y" * 200001')
  expect(checked.timedOut).toBe(false)
  expect(checked.traceback === large.stderr).toBe(true)
  expect(checked.stderr.length).toBe(200_000)
  expect(checked.stderr.startsWith('yyy')).toBe(true)
  expect(checked.stderr.endsWith('…(truncated)')).toBe(true)

  const printed = await run('print("z" * 200001)')
  expect(printed.timedOut).toBe(false)
  expect(printed.stdout.endsWith('…(truncated)')).toBe(true)
  expect(printed.stdout.length).toBe(100_000)
  expect(await run('print(1)')).toMatchObject({ stdout: '1\n', stderr: '', timedOut: false })
})

test('opaque worker policy, timeouts and independent staff submissions', async ({ page, baseURL }) => {
  const verifyPolicy = await observePolicy(page, baseURL!)
  const run = await openRunner(page)
  expect(await run('import pyodide_js\nprint(7)')).toMatchObject({ stdout: '7\n', stderr: '' })
  const frame = page.locator('iframe[title="Python runtime"]')
  await expect(frame).toHaveAttribute('sandbox', 'allow-scripts')
  await verifyPolicy()
  expect((await run('while True: pass')).timedOut).toBe(true)
  await expect(frame).toHaveCount(0)
  expect((await run('print(8)')).stdout).toBe('8\n')
  expect((await run('import math\nmath.qa_marker = 42\nprint(6)', true)).stdout).toBe('6\n')
  await expect(frame).toHaveCount(0)
  expect((await run('import math\nprint(hasattr(math, "qa_marker"))', true)).stdout).toBe('False\n')
  await expect(frame).toHaveCount(0)

  const workers = new Set<string>()
  page.on('worker', worker => { if (worker.url().startsWith('blob:null/')) workers.add(worker.url()) })
  const view = await openBatch(page, mixed, 3)
  const cards = view.locator('[data-batch-submission]')
  await expect(view.getByText('Checks are a guide; read the code.')).toBeVisible()
  for (const [index, summary] of ['1 of 1 check failed', '1 of 1 check passed', '1 not run'].entries()) {
    const card = cards.filter({ hasText: 'Sample Test ' + index })
    await expect(card).toContainText(summary, { timeout: 30000 })
    await expect(card).toHaveAttribute('data-batch-selected', String(index === 1))
  }
  await expect(frame).toHaveCount(0)
  expect(workers.size).toBe(3)
})

test.describe('Staff Batch Review', () => {
  async function checkBrowserAccess(page: Page, baseURL: string, mode: BatchProbe['mode']) {
    // Pause the first asset until the reviewer has unsaved work in this tab.
    let start!: () => void
    const ready = new Promise<void>(resolve => { start = resolve })
    const verifyPolicy = await observePolicy(page, baseURL, { mode, ready })
    const asset = page.waitForRequest('**/assets/pyodide/*/python-*.mjs')
    const view = await openBatch(page, restricted, 1)
    // Check the policy on the live document, independently of the Python import surface.
    const base = new URL('.', (await asset).url())
    expect(base.origin).toBe(new URL(baseURL).origin)
    expect(base.pathname).toMatch(/^\/assets\/pyodide\/[a-f0-9]{12}\/$/)
    const runtime = page.locator('iframe[title="Python runtime"]')
    await expect(runtime).toHaveAttribute('sandbox', 'allow-scripts')
    await expect(runtime).toHaveAttribute('referrerpolicy', 'no-referrer')
    const policy = await runtime.evaluate(frame => {
      const doc = new DOMParser().parseFromString((frame as HTMLIFrameElement).srcdoc, 'text/html')
      return doc.querySelector('meta[http-equiv="Content-Security-Policy"]')?.getAttribute('content')
    })
    expect(policy?.replace(/'nonce-[^']+'/, "'nonce'")).toBe(
      `default-src 'none'; base-uri 'none'; form-action 'none'; script-src 'nonce' 'wasm-unsafe-eval' ${base}pyodide.asm.mjs; connect-src ${base}; worker-src blob:`,
    )
    const card = view.locator('[data-batch-submission]')
    const feedback = view.getByRole('textbox', { name: /Feedback for every approved submission/ })
    await expect(card).toContainText('Running checks')
    await feedback.fill('QA review in progress')
    await page.evaluate(() => {
      document.documentElement.dataset.qaReview = 'present'
      localStorage.setItem('qa-review', 'present')
      document.cookie = 'qa-review=present; Path=/; SameSite=Strict'
    })
    // These markers check that the review page keeps its state. The cookie
    // assertion runs in the parent page and says nothing about worker reads.
    const markers = () => page.evaluate(() => ({
      url: location.href,
      document: document.documentElement.dataset.qaReview,
      storage: localStorage.getItem('qa-review'),
      cookie: document.cookie.split('; ').includes('qa-review=present'),
    }))
    const before = await markers()
    expect(before).toMatchObject({ document: 'present', storage: 'present', cookie: true })
    start()
    // The grouped import stops at the first missing name. Check every binding separately.
    await expect(card).toContainText('1 of 1 check passed', { timeout: 30_000 })
    await verifyPolicy()
    await expect(page.locator('iframe[title="Python runtime"]')).toHaveCount(0)
    expect(await markers()).toEqual(before)
    await expect(feedback).toHaveValue('QA review in progress')
  }

  test('Escape attempt blocked', async ({ page, baseURL }) => {
    await checkBrowserAccess(page, baseURL!, 'shipped')
  })

  test('Escape attempt blocked through the worker policy diagnostic', async ({ page, baseURL }) => {
    await checkBrowserAccess(page, baseURL!, 'instrumented')
  })

  test('No cross-card bleed', async ({ page }) => {
    async function result(card: Locator) {
      const summary = card.getByText('1 of 1 check passed', { exact: true })
      await expect(summary).toBeVisible({ timeout: 30_000 })
      await expect(card).toHaveAttribute('data-batch-selected', 'true')
      await expect(page.locator('iframe[title="Python runtime"]')).toHaveCount(0)
      return {
        source: await card.locator('pre code').innerText(),
        summary: await summary.innerText(),
        selected: await card.getAttribute('data-batch-selected'),
      }
    }
    const baseline = await openBatch(page, alone, 1)
    const expected = await result(baseline.locator('[data-batch-submission]'))
    const workers = new Set<string>()
    page.on('worker', worker => { if (worker.url().startsWith('blob:null/')) workers.add(worker.url()) })
    const view = await openBatch(page, paired, 2)
    const cards = view.locator('[data-batch-submission]')
    await expect(cards.first()).toContainText('Sample Test 0')
    await expect(cards.first()).toContainText('Running checks')
    await expect(cards.last()).toContainText('Checks queued')
    await expect(cards.first()).toContainText('1 of 1 check failed', { timeout: 30_000 })
    await expect(cards.first()).toHaveAttribute('data-batch-selected', 'false')
    expect(await result(cards.last())).toEqual(expected)
    expect(workers.size).toBe(2)
  })
})
