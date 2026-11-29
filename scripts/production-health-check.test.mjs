import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

import {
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

test('retries a transient HTTP failure', async () => {
  let requests = 0
  const fetchImpl = async () => {
    requests += 1
    return requests === 1 ? new Response(null, { status: 503 }) : Response.json({ status: 'ok' })
  }

  const payload = await fetchJsonWithRetry('https://api.example.test/health', 'Health endpoint', {
    attempts: 2,
    fetchImpl,
  })

  assert.equal(requests, 2)
  assert.equal(payload.status, 'ok')
})

test('reports invalid JSON without leaking a response body', async () => {
  const fetchImpl = async () => new Response('<html>private response details</html>')

  await assert.rejects(
    fetchJsonWithRetry('https://api.example.test/ready', 'Readiness endpoint', { attempts: 1, fetchImpl }),
    { message: 'Readiness endpoint failed after 1 attempt(s): Readiness endpoint returned invalid JSON' },
  )
})

function fixtureFetch(scenario) {
  return async (url, { signal }) => {
    switch (String(url)) {
      case 'https://web.example.test/':
        if (scenario === 'web-http') return new Response(null, { status: 503 })
        if (scenario === 'web-timeout') {
          await new Promise((resolve, reject) => {
            const timer = setTimeout(resolve, 2_000)
            signal.addEventListener('abort', () => {
              clearTimeout(timer)
              reject(signal.reason)
            }, { once: true })
          })
        }
        return new Response(
          scenario === 'web-outage'
            ? '<title>Site not available</title><p>usage_exceeded</p>'
            : '<div id="root"></div><script crossorigin src="/assets/index-ABcdEF12.js" type="module"></script>',
          { headers: { 'content-type': 'text/html' } },
        )
      case 'https://web.example.test/assets/index-ABcdEF12.js':
        if (scenario === 'asset-missing') return new Response(null, { status: 404 })
        if (scenario === 'asset-fallback') {
          return new Response('<div id="root"></div>', { headers: { 'content-type': 'text/html' } })
        }
        return new Response('export {}', { headers: { 'content-type': 'application/javascript' } })
      case 'https://api.example.test/health':
        return scenario === 'liveness-http'
          ? new Response(null, { status: 502 })
          : Response.json({ status: 'ok' })
      case 'https://api.example.test/ready':
        if (scenario === 'readiness-http') return new Response(null, { status: 503 })
        const scheduler = {
          'scheduler-stale': { status: 'stale', age_seconds: 8_220 },
          'scheduler-no-success': { status: 'stale', age_seconds: null },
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
const probes = ['Web app', 'API liveness', 'API readiness', 'Scheduler freshness']
const rehearsals = [
  ['healthy', {}],
  ['web-http', { 'Web app': /root returned HTTP 503/ }],
  ['web-outage', { 'Web app': /hosting outage page/ }],
  ['web-timeout', { 'Web app': /timed out after 100ms/ }],
  ['asset-missing', { 'Web app': /JavaScript entry returned HTTP 404/ }],
  ['asset-fallback', { 'Web app': /non-JavaScript content type/ }],
  ['liveness-http', { 'API liveness': /Health endpoint returned HTTP 502/ }],
  ['readiness-queue', { 'API readiness': /expected "not_required"/ }],
  ['readiness-http', {
    'API readiness': /Readiness endpoint returned HTTP 503/,
    'Scheduler freshness': /readiness request failed/,
  }],
  ['scheduler-stale', { 'Scheduler freshness': /stale \(age 8220s\)/ }],
  ['scheduler-no-success', { 'Scheduler freshness': /No successful scheduler checkpoint age/ }],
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
        WEB_URL: 'https://web.example.test/',
        HEALTH_URL: 'https://api.example.test/health',
        READINESS_URL: 'https://api.example.test/ready',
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
    for (const probe of probes) {
      const row = summary.split('\n').find((line) => line.startsWith(`- ${probe} — `))
      assert.ok(row, `Missing summary row for ${probe}`)
      assert.match(row, failures[probe] ? / — FAIL \(\d+ms\)/ : / — PASS \(\d+ms\)/)
      if (failures[probe]) assert.match(row, failures[probe])
    }
    t.diagnostic(`monitor exit ${result.status}; ${Object.keys(failures).join(', ') || 'all probes passed'}`)
  })
}
