import { expect, test } from '../../web/node_modules/@playwright/test/index.mjs'
import { checkedLifecycle } from './ownership.mjs'

const cohort = process.env.QA_PYTHON_COHORT
const session = process.env.DEV_LIFECYCLE_SESSION
if (!cohort || !/^\d+$/.test(cohort) || !session) throw new Error('Set QA_PYTHON_COHORT and DEV_LIFECYCLE_SESSION.')

// The trusted test harness checks the actual worker environment. No test bridge
// or extra privileges ship with the worker. The API stand-in never leaves loopback.
test('opaque worker policy, timeouts and independent staff submissions', async ({ page, baseURL }, info) => {
  test.setTimeout(120_000)
  const owner = 'python-isolation-' + info.project.name
  checkedLifecycle(session, 'claim', owner)
  try {
    const blocked = [baseURL + '/api/v1/qa-blocked', 'https://qa-api.invalid/qa-blocked']
    const reached: string[] = []
    for (const url of blocked) await page.route(url, route => {
      reached.push(url)
      return route.fulfill({ headers: { 'Access-Control-Allow-Origin': '*' }, body: 'unexpected' })
    })
    const policy = page.waitForEvent('console', { predicate: message => message.text().startsWith('QA policy ') })
    await page.route('**/assets/pyodide/*/python-*.mjs', async route => {
      const response = await route.fetch()
      expect(response.headers()['access-control-allow-origin']).toBe('*')
      const diagnostics = `(async () => {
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
          try { await fetch(url) } catch (e) { result[url] = e.name }
        }
        console.warn('QA policy ' + JSON.stringify(result))
      })();\n`
      await route.fulfill({ response, body: diagnostics + await response.text() })
    }, { times: 1 })

    // Use the dev server module directly, with no app state or credentials.
    await page.goto('/src/python/pythonRunner.ts')
    const run = (code: string, isolated = false) => page.evaluate(async ({ code, isolated }) => {
      const load = (url: string) => import(/* @vite-ignore */ url)
      await load('/@vite/client')
      const runtime = await load('/src/python/pythonRunner.ts')
      return runtime.runPython({ code }, isolated)
    }, { code, isolated })
    expect(await run('import pyodide_js\nprint(7)')).toMatchObject({ stdout: '7\n', stderr: '' })
    const frame = page.locator('iframe[title="Python runtime"]')
    await expect(frame).toHaveAttribute('sandbox', 'allow-scripts')
    expect(JSON.parse((await policy).text().slice('QA policy '.length))).toMatchObject({
      origin: 'null', window: 'undefined', parent: 'undefined', document: 'undefined',
      cookies: 'undefined', storage: 'undefined', dynamicCode: 'EvalError', database: 'SecurityError',
      [blocked[0]]: 'TypeError', [blocked[1]]: 'TypeError',
    })
    expect(reached).toEqual([])
    expect((await run('while True: pass')).timedOut).toBe(true)
    await expect(frame).toHaveCount(0)
    expect((await run('print(8)')).stdout).toBe('8\n')
    expect((await run('import math\nmath.qa_marker = 42\nprint(6)', true)).stdout).toBe('6\n')
    await expect(frame).toHaveCount(0)
    expect((await run('import math\nprint(hasattr(math, "qa_marker"))', true)).stdout).toBe('False\n')
    await expect(frame).toHaveCount(0)

    await page.goto(`/admin/grading?cohort_id=${cohort}&qa_user=2`)
    const batch = page.getByRole('button', { name: 'Batch review' })
    await batch.waitFor()
    const workers = new Set<string>()
    page.on('worker', worker => { if (worker.url().startsWith('blob:null/')) workers.add(worker.url()) })
    await batch.click()
    const view = page.getByRole('region', { name: 'Batch review' })
    const cards = view.locator('[data-batch-submission]')
    await expect(cards).toHaveCount(3)
    await expect(view.getByText('Checks are a guide; read the code.')).toBeVisible()
    for (const [index, summary] of ['1 of 1 check failed', '1 of 1 check passed', '1 not run'].entries()) {
      const card = cards.filter({ hasText: 'Sample Test ' + index })
      await expect(card).toContainText(summary, { timeout: 30000 })
      await expect(card).toHaveAttribute('data-batch-selected', String(index === 1))
    }
    await expect(frame).toHaveCount(0)
    expect(workers.size).toBe(3)
  } finally {
    await page.close()
    checkedLifecycle(session, 'release', owner)
  }
})
