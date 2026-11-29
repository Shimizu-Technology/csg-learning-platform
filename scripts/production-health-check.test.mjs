import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

import {
  appEntryPath,
  fetchJsonWithRetry,
  validateHealthPayload,
  validateReadinessPayload,
} from './production-health-check.mjs'

test('validates the expected API health contract', () => {
  assert.equal(validateHealthPayload({ status: 'ok' }).status, 'ok')
  assert.equal(
    validateReadinessPayload({ status: 'ok', checks: { database: 'ok', queue: 'not_required' } }).checks.queue,
    'not_required',
  )
})

test('retries transient HTTP failures with 5s and 15s backoff', async () => {
  let requests = 0
  const delays = []
  const fetchImpl = async () => {
    requests += 1
    return requests < 3 ? new Response(null, { status: 503 }) : Response.json({ status: 'ok' })
  }

  const payload = await fetchJsonWithRetry('https://api.example.test/health', 'Health endpoint', {
    fetchImpl,
    wait: async (milliseconds) => { delays.push(milliseconds) },
  })

  assert.equal(requests, 3)
  assert.deepEqual(delays, [5_000, 15_000])
  assert.equal(payload.status, 'ok')
})

test('reports invalid JSON without leaking a response body', async () => {
  const fetchImpl = async () => new Response('<html>private response details</html>')

  await assert.rejects(
    fetchJsonWithRetry('https://api.example.test/ready', 'Readiness endpoint', { attempts: 1, fetchImpl }),
    { message: 'Readiness endpoint failed after 1 attempt(s): Readiness endpoint returned invalid JSON' },
  )
})

test('finds the entry in the Vite production shell snapshot', async () => {
  const fixture = new URL('./fixtures/production-health-vite-index.html', import.meta.url)
  assert.match(appEntryPath(await readFile(fixture, 'utf8')), /^\/assets\/index-[\w-]{8}\.js$/)
})

function fixtureFetch(primaryScenario) {
  return async (url, { signal }) => {
    const address = new URL(url)
    const secondary = address.hostname.endsWith('.example.org')
    const scenario = secondary ? 'healthy' : primaryScenario
    if (secondary) address.hostname = address.hostname.replace(/\.org$/, '.test')
    const appRoot = '<div id="root"></div>'
    const appEntry = '<script crossorigin src="/assets/index-ABcdEF12.js" type="module"></script>'

    switch (address.href) {
      case 'https://web.example.test/':
        if (scenario === 'web-http') return new Response(null, { status: 503 })
        if (scenario === 'web-content-type') {
          const response = new Response(appRoot + appEntry, { headers: { 'content-type': 'text/plain' } })
          response.text = async () => { throw new Error('Non-HTML root body must stay unread') }
          return response
        }
        if (scenario === 'web-timeout') {
          await new Promise((resolve, reject) => {
            const timer = setTimeout(resolve, 2_000)
            signal.addEventListener('abort', () => {
              clearTimeout(timer)
              reject(signal.reason)
            }, { once: true })
          })
        }
        const html = {
          'web-outage': '<title>Site not available</title><p>usage_exceeded</p>',
          'web-missing-root': appEntry,
          'web-missing-entry': appRoot + '<script type="module" src="/src/main.tsx"></script>',
        }
        return new Response(html[scenario] ?? appRoot + appEntry, { headers: { 'content-type': 'text/html' } })
      case 'https://web.example.test/assets/index-ABcdEF12.js':
        if (scenario === 'asset-missing') return new Response(null, { status: 404 })
        if (scenario === 'asset-fallback') {
          return new Response('<div id="root"></div>', { headers: { 'content-type': 'text/html' } })
        }
        if (scenario === 'asset-cause') {
          const cause = Object.assign(new Error('lookup did not finish'), { code: 'EAI_AGAIN' })
          throw new TypeError('fetch failed', { cause })
        }
        return new Response(scenario === 'asset-empty' ? '' : 'export {}', {
          headers: { 'content-type': 'application/javascript' },
        })
      case 'https://api.example.test/health':
        return scenario === 'liveness-http'
          ? new Response(null, { status: 502 })
          : Response.json({ status: 'ok' })
      case 'https://api.example.test/ready':
        if (scenario === 'readiness-http') {
          return Response.json({
            status: 'unavailable',
            checks: { database: 'failed', queue: 'private queue value', secret: 'private check details' },
            internal: 'private payload details',
          }, { status: 503 })
        }
        const scheduler = {
          'scheduler-stale': { status: 'stale', age_seconds: 8_220 },
          'scheduler-no-success': { status: 'stale', age_seconds: null },
          'scheduler-ok-null': { status: 'ok', age_seconds: null },
          'scheduler-missing': undefined,
        }
        return Response.json({
          status: 'ok',
          checks: { database: 'ok', queue: scenario === 'readiness-queue' ? 'ok' : 'not_required' },
          scheduler: Object.hasOwn(scheduler, scenario) ? scheduler[scenario] : { status: 'ok', age_seconds: 1_020 },
        })
      default:
        throw new Error(`Unexpected request to ${url}`)
    }
  }
}

const monitor = fileURLToPath(new URL('./production-health-check.mjs', import.meta.url))
const targets = ['First school', 'Second school'].map((name, index) => {
  const domain = index === 0 ? 'example.test' : 'example.org'
  return {
    name,
    webUrl: `https://web.${domain}/`,
    healthUrl: `https://api.${domain}/health`,
    readinessUrl: `https://api.${domain}/ready`,
  }
})
const probes = {
  'Web app': 'webUrl',
  'API liveness': 'healthUrl',
  'API readiness': 'readinessUrl',
  'Scheduler freshness': 'readinessUrl',
}
const rehearsals = [
  ['healthy', {}],
  ['web-http', { 'Web app': /root returned HTTP 503/ }],
  ['web-outage', { 'Web app': /hosting outage page/ }],
  ['web-missing-root', { 'Web app': /missing the app root/ }],
  ['web-missing-entry', { 'Web app': /missing its hashed JavaScript entry/ }],
  ['web-content-type', { 'Web app': /root returned a non-HTML content type/ }],
  ['web-timeout', { 'Web app': /timed out after 100ms/ }],
  ['asset-missing', { 'Web app': /\/assets\/index-ABcdEF12\.js returned HTTP 404/ }],
  ['asset-fallback', { 'Web app': /\/assets\/index-ABcdEF12\.js returned a non-JavaScript content type/ }],
  ['asset-empty', { 'Web app': /\/assets\/index-ABcdEF12\.js was empty/ }],
  ['asset-cause', { 'Web app': /\/assets\/index-ABcdEF12\.js fetch failed · EAI_AGAIN/ }],
  ['liveness-http', { 'API liveness': /Health endpoint returned HTTP 502/ }],
  ['readiness-queue', { 'API readiness': /expected "not_required"/ }],
  ['readiness-http', {
    'API readiness': /Readiness endpoint returned HTTP 503 \(database=failed\)$/,
    'Scheduler freshness': /readiness request failed/,
  }],
  ['scheduler-stale', { 'Scheduler freshness': /stale at 2h 17m \(8220s\)/ }],
  ['scheduler-no-success', { 'Scheduler freshness': /No successful scheduler checkpoint age/ }],
  ['scheduler-ok-null', { 'Scheduler freshness': /invalid checkpoint age/ }],
  ['scheduler-missing', { 'Scheduler freshness': /scheduler field returned a non-object/ }],
]

for (const [scenario, failures] of rehearsals) {
  test(`CLI rehearsal: ${scenario}`, async (t) => {
    const directory = await mkdtemp(join(tmpdir(), 'production-health-'))
    t.after(() => rm(directory, { recursive: true, force: true }))
    const summaryPath = join(directory, 'summary.md')
    // Install the stub before the actual CLI starts. No listener or network access is needed.
    const fixture = `globalThis.fetch = (${fixtureFetch.toString()})(${JSON.stringify(scenario)})`
    const preload = `data:text/javascript,${encodeURIComponent(fixture)}`
    const result = spawnSync(process.execPath, ['--import', preload, monitor], {
      encoding: 'utf8',
      timeout: 5_000,
      env: {
        ...process.env,
        HEALTH_CHECK_TARGETS: JSON.stringify(targets),
        EXPECTED_QUEUE_STATUS: 'not_required',
        HEALTH_CHECK_ATTEMPTS: '1',
        HEALTH_CHECK_TIMEOUT_MS: '100',
        GITHUB_STEP_SUMMARY: summaryPath,
      },
    })

    assert.ifError(result.error)
    const expectedExit = Object.keys(failures).length ? 1 : 0
    assert.equal(result.status, expectedExit, result.stderr + result.stdout)
    const summary = await readFile(summaryPath, 'utf8')
    assert.doesNotMatch(summary + result.stdout, /private (queue|check|payload)|lookup did not finish/)
    const rows = summary.split('\n').filter((line) => line.startsWith('- '))
    assert.equal(rows.length, targets.length * Object.keys(probes).length)
    for (const [index, target] of targets.entries()) {
      for (const [probe, urlKey] of Object.entries(probes)) {
        const prefix = `- ${target.name} · ${probe} · ${target[urlKey]} — `
        const row = rows.find((line) => line.startsWith(prefix))
        assert.ok(row, `Missing summary row for ${prefix}`)
        const failure = index === 0 && failures[probe]
        assert.match(row, failure ? / — FAIL \(\d+ms\)/ : / — PASS \(\d+ms\)/)
        if (failure) assert.match(row, failure)
      }
    }
    t.diagnostic(`monitor exit ${result.status}; ${Object.keys(failures).join(', ') || 'all probes passed'}`)
  })
}
