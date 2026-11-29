import { appendFile } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'

const DEFAULT_WEB_URL = 'https://learn.codeschoolofguam.com/'
const DEFAULT_HEALTH_URL = 'https://csg-learn-api.onrender.com/health'
const DEFAULT_READINESS_URL = 'https://csg-learn-api.onrender.com/api/v1/ready'
const DEFAULT_EXPECTED_QUEUE_STATUS = 'not_required'

function requireObject(value, label) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    throw new Error(`${label} returned a non-object JSON payload`)
  }

  return value
}

export function validateHealthPayload(payload) {
  const health = requireObject(payload, 'Health endpoint')
  if (health.status !== 'ok') {
    throw new Error('Health endpoint did not report status=ok')
  }

  return health
}

export function validateReadinessPayload(payload, expectedQueueStatus = DEFAULT_EXPECTED_QUEUE_STATUS) {
  const readiness = requireObject(payload, 'Readiness endpoint')
  const checks = requireObject(readiness.checks, 'Readiness checks')

  if (readiness.status !== 'ok') {
    throw new Error('Readiness endpoint did not report status=ok')
  }
  if (checks.database !== 'ok') {
    throw new Error('Readiness database check did not report ok')
  }
  if (checks.queue !== expectedQueueStatus) {
    throw new Error(`Readiness queue check did not report the expected ${JSON.stringify(expectedQueueStatus)}`)
  }

  return readiness
}

function schedulerDetails(payload) {
  const scheduler = requireObject(
    requireObject(payload, 'Readiness endpoint').scheduler,
    'Readiness scheduler field',
  )
  const { status, age_seconds: age } = scheduler
  if (status === 'stale' && age === null) {
    throw new Error('No successful scheduler checkpoint age available')
  }
  if (!Number.isSafeInteger(age) || age < 0) {
    throw new Error('Scheduler returned an invalid checkpoint age')
  }
  if (status === 'stale') {
    throw new Error(`Oldest scheduler checkpoint is stale (age ${age}s)`)
  }
  if (status !== 'ok') {
    throw new Error('Scheduler did not report status=ok')
  }

  return `oldest checkpoint age ${age}s`
}

function delay(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds))
}

async function withRetry(label, { attempts, timeoutMs }, probe) {
  let lastError

  for (let attempt = 1; attempt <= attempts; attempt += 1) {
    const signal = AbortSignal.timeout(timeoutMs)
    try {
      return await probe(signal)
    } catch (error) {
      lastError = signal.aborted ? `timed out after ${timeoutMs}ms` : error.message
      if (attempt < attempts) await delay(attempt * 1_000)
    }
  }

  throw new Error(`${label} failed after ${attempts} attempt(s): ${lastError}`)
}

export async function fetchJsonWithRetry(
  url,
  label,
  { attempts = 3, timeoutMs = 15_000, fetchImpl = fetch } = {},
) {
  return withRetry(label, { attempts, timeoutMs }, async (signal) => {
    const response = await fetchImpl(url, {
      headers: { accept: 'application/json' },
      redirect: 'error',
      signal,
    })

    if (!response.ok) {
      await response.body?.cancel()
      throw new Error(`${label} returned HTTP ${response.status}`)
    }

    try {
      return await response.json()
    } catch {
      throw new Error(`${label} returned invalid JSON`)
    }
  })
}

function appEntryPath(html) {
  const outagePage = /\busage[\s_-]+exceeded\b|\bsite\s+(?:is\s+|has\s+been\s+)?(?:suspended|not\s+available|paused)\b/i
  if (outagePage.test(html)) {
    throw new Error('Web app returned a hosting outage page')
  }
  if (!/<div\b[^>]*\sid=["']root["']/i.test(html)) {
    throw new Error('Web app response is missing the app root')
  }

  for (const [script] of html.matchAll(/<script\b[^>]*>/gi)) {
    if (/\stype=["']module["']/i.test(script)) {
      const path = script.match(/\ssrc=["'](\/assets\/[\w-]+-[\w-]{8,}\.js)["']/i)?.[1]
      if (path) return path
    }
  }
  throw new Error('Web app response is missing its hashed JavaScript entry')
}

async function checkWeb(webUrl, { attempts, timeoutMs, fetchImpl }) {
  await withRetry('Web app', { attempts, timeoutMs }, async (signal) => {
    const root = await fetchImpl(webUrl, { headers: { accept: 'text/html' }, redirect: 'error', signal })
    if (root.status !== 200) {
      await root.body?.cancel()
      throw new Error(`Web root returned HTTP ${root.status}`)
    }
    const entryPath = appEntryPath(await root.text())
    if (!/^text\/html(?:;|$)/i.test(root.headers.get('content-type') ?? '')) {
      throw new Error('Web root returned a non-HTML content type')
    }

    const entry = await fetchImpl(new URL(entryPath, webUrl), { redirect: 'error', signal })
    if (entry.status !== 200) {
      await entry.body?.cancel()
      throw new Error(`Web JavaScript entry returned HTTP ${entry.status}`)
    }
    if (!/^(?:text|application)\/(?:java|ecma)script(?:;|$)/i.test(entry.headers.get('content-type') ?? '')) {
      await entry.body?.cancel()
      throw new Error('Web JavaScript entry returned a non-JavaScript content type')
    }
    if ((await entry.arrayBuffer()).byteLength === 0) {
      throw new Error('Web JavaScript entry was empty')
    }
  })
  return 'HTML and JavaScript entry returned HTTP 200'
}

async function recordProbe(name, probe) {
  const started = performance.now()
  try {
    const detail = await probe()
    return { name, ok: true, detail, durationMs: Math.round(performance.now() - started) }
  } catch (error) {
    return { name, ok: false, detail: error.message, durationMs: Math.round(performance.now() - started) }
  }
}

export async function runProductionHealthCheck({
  webUrl = DEFAULT_WEB_URL,
  healthUrl = DEFAULT_HEALTH_URL,
  readinessUrl = DEFAULT_READINESS_URL,
  expectedQueueStatus = DEFAULT_EXPECTED_QUEUE_STATUS,
  attempts = 3,
  timeoutMs = 15_000,
  fetchImpl = fetch,
} = {}) {
  const options = { attempts, timeoutMs, fetchImpl }
  // Share one database-backed request while evaluating readiness and freshness separately.
  const readiness = fetchJsonWithRetry(readinessUrl, 'Readiness endpoint', options)

  return Promise.all([
    recordProbe('Web app', () => checkWeb(webUrl, options)),
    recordProbe('API liveness', async () => {
      validateHealthPayload(await fetchJsonWithRetry(healthUrl, 'Health endpoint', options))
      return 'status=ok'
    }),
    recordProbe('API readiness', async () => {
      const checks = validateReadinessPayload(await readiness, expectedQueueStatus).checks
      return `database=${checks.database}, queue=${checks.queue}`
    }),
    recordProbe('Scheduler freshness', async () => {
      const payload = await readiness.catch(() => {
        throw new Error('Checkpoint could not be read because the readiness request failed')
      })
      return schedulerDetails(payload)
    }),
  ])
}

function positiveInteger(value, fallback, label) {
  if (value === undefined || value === '') return fallback

  const parsed = Number(value)
  if (!Number.isInteger(parsed) || parsed <= 0) {
    throw new Error(`${label} must be a positive integer`)
  }

  return parsed
}

async function main() {
  const env = process.env
  const results = await runProductionHealthCheck({
    webUrl: env.WEB_URL || DEFAULT_WEB_URL,
    healthUrl: env.HEALTH_URL || DEFAULT_HEALTH_URL,
    readinessUrl: env.READINESS_URL || DEFAULT_READINESS_URL,
    expectedQueueStatus: env.EXPECTED_QUEUE_STATUS || DEFAULT_EXPECTED_QUEUE_STATUS,
    attempts: positiveInteger(env.HEALTH_CHECK_ATTEMPTS, 3, 'HEALTH_CHECK_ATTEMPTS'),
    timeoutMs: positiveInteger(env.HEALTH_CHECK_TIMEOUT_MS, 15_000, 'HEALTH_CHECK_TIMEOUT_MS'),
  })
  const lines = results.map(({ name, ok, detail, durationMs }) =>
    `${name} — ${ok ? 'PASS' : 'FAIL'} (${durationMs}ms) — ${detail}`,
  )
  for (const line of lines) console.log(`[production-health] ${line}`)

  if (env.GITHUB_STEP_SUMMARY) {
    await appendFile(env.GITHUB_STEP_SUMMARY, `## Production health\n\n${lines.map((line) => `- ${line}`).join('\n')}\n`)
  }
  return results.some(({ ok }) => !ok) ? 1 : 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main()
    .then((code) => { process.exitCode = code })
    .catch((error) => {
      console.error(`[production-health] failed: ${error.message}`)
      process.exitCode = 1
    })
}
