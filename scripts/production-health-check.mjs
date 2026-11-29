import { appendFile } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'

const DEFAULT_EXPECTED_QUEUE_STATUS = 'not_required'
const RETRY_DELAYS_MS = [5_000, 15_000]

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
  const hours = Math.floor(age / 3_600)
  const minutes = Math.floor(age / 60) % 60
  const duration = `${hours}h ${minutes}m (${age}s)`
  if (status === 'stale') {
    throw new Error(`Oldest scheduler checkpoint is stale at ${duration}`)
  }
  if (status !== 'ok') {
    throw new Error('Scheduler did not report status=ok')
  }

  return `oldest checkpoint age ${duration}`
}

function delay(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds))
}

async function withRetry(label, { attempts, timeoutMs, wait = delay }, probe) {
  let lastError

  for (let attempt = 1; attempt <= attempts; attempt += 1) {
    const signal = AbortSignal.timeout(timeoutMs)
    try {
      return await probe(signal)
    } catch (error) {
      const cause = error.cause?.code || error.cause?.message
      lastError = [error.message, signal.aborted && `timed out after ${timeoutMs}ms`, cause]
        .filter(Boolean).join(' · ')
      if (attempt < attempts) {
        await wait(RETRY_DELAYS_MS[Math.min(attempt - 1, RETRY_DELAYS_MS.length - 1)])
      }
    }
  }

  throw new Error(`${label} failed after ${attempts} attempt(s): ${lastError}`)
}

async function readinessFailureDetails(response) {
  const payload = await response.json().catch((error) => {
    if (!(error instanceof SyntaxError)) throw error
    return null
  })
  const { database, queue } = payload?.checks ?? {}
  return [
    ['ok', 'failed'].includes(database) && `database=${database}`,
    ['ok', 'failed', 'not_required'].includes(queue) && `queue=${queue}`,
  ].filter(Boolean).join(', ')
}

export async function fetchJsonWithRetry(
  url,
  label,
  { attempts = 3, timeoutMs = 15_000, fetchImpl = fetch, readiness = false, wait } = {},
) {
  return withRetry(label, { attempts, timeoutMs, wait }, async (signal) => {
    const response = await fetchImpl(url, {
      headers: { accept: 'application/json' },
      redirect: 'error',
      signal,
    })

    if (!response.ok) {
      let details = ''
      if (readiness && response.status === 503 && /^application\/(?:[\w.-]+\+)?json(?:;|$)/i.test(response.headers.get('content-type') ?? '')) {
        details = await readinessFailureDetails(response)
      } else {
        await response.body?.cancel()
      }
      throw new Error(`${label} returned HTTP ${response.status}${details ? ` (${details})` : ''}`)
    }

    try {
      return await response.json()
    } catch (error) {
      if (!(error instanceof SyntaxError)) throw error
      throw new Error(`${label} returned invalid JSON`)
    }
  })
}

export function appEntryPath(html) {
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
    if (!/^text\/html(?:;|$)/i.test(root.headers.get('content-type') ?? '')) {
      await root.body?.cancel()
      throw new Error('Web root returned a non-HTML content type')
    }
    const entryPath = appEntryPath(await root.text())
    await checkWebEntry(new URL(entryPath, webUrl), { fetchImpl, signal })
  })
  return 'HTML and JavaScript entry returned HTTP 200'
}

async function checkWebEntry(url, { fetchImpl, signal }) {
  try {
    const entry = await fetchImpl(url, { redirect: 'error', signal })
    if (entry.status !== 200) {
      await entry.body?.cancel()
      throw new Error(`returned HTTP ${entry.status}`)
    }
    if (!/^(?:text|application)\/(?:java|ecma)script(?:;|$)/i.test(entry.headers.get('content-type') ?? '')) {
      await entry.body?.cancel()
      throw new Error('returned a non-JavaScript content type')
    }
    if ((await entry.arrayBuffer()).byteLength === 0) {
      throw new Error('was empty')
    }
  } catch (error) {
    throw new Error(`Web JavaScript entry ${url.pathname} ${error.message}`, { cause: error.cause })
  }
}

async function recordProbe(targetName, name, url, probe) {
  const started = performance.now()
  try {
    const detail = await probe()
    return { targetName, name, url, ok: true, detail, durationMs: Math.round(performance.now() - started) }
  } catch (error) {
    return { targetName, name, url, ok: false, detail: error.message, durationMs: Math.round(performance.now() - started) }
  }
}

function checkTarget({ name, webUrl, healthUrl, readinessUrl }, options) {
  // Share one database-backed request while evaluating readiness and freshness separately.
  const readiness = fetchJsonWithRetry(readinessUrl, 'Readiness endpoint', { ...options, readiness: true })

  return Promise.all([
    recordProbe(name, 'Web app', webUrl, () => checkWeb(webUrl, options)),
    recordProbe(name, 'API liveness', healthUrl, async () => {
      validateHealthPayload(await fetchJsonWithRetry(healthUrl, 'Health endpoint', options))
      return 'status=ok'
    }),
    recordProbe(name, 'API readiness', readinessUrl, async () => {
      const checks = validateReadinessPayload(await readiness, options.expectedQueueStatus).checks
      return `database=${checks.database}, queue=${checks.queue}`
    }),
    recordProbe(name, 'Scheduler freshness', readinessUrl, async () => {
      const payload = await readiness.catch(() => {
        throw new Error('Checkpoint could not be read because the readiness request failed')
      })
      return schedulerDetails(payload)
    }),
  ])
}

function parseTargets(value) {
  let targets
  try {
    targets = JSON.parse(value)
  } catch {
    throw new Error('HEALTH_CHECK_TARGETS must be a JSON array of named targets')
  }
  if (!Array.isArray(targets) || targets.length === 0) {
    throw new Error('HEALTH_CHECK_TARGETS must contain at least one target')
  }
  for (const [index, target] of targets.entries()) {
    const label = `HEALTH_CHECK_TARGETS entry ${index + 1}`
    if (typeof target?.name !== 'string' || !target.name.trim()) {
      throw new Error(`${label} needs a name`)
    }
    for (const field of ['webUrl', 'healthUrl', 'readinessUrl']) {
      const url = typeof target[field] === 'string' && URL.canParse(target[field]) && new URL(target[field])
      if (!url || !['http:', 'https:'].includes(url.protocol) || url.username || url.password) {
        throw new Error(`${label} needs a valid HTTP(S) ${field} without credentials`)
      }
    }
  }
  return targets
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
  const targets = parseTargets(env.HEALTH_CHECK_TARGETS)
  const options = {
    expectedQueueStatus: env.EXPECTED_QUEUE_STATUS || DEFAULT_EXPECTED_QUEUE_STATUS,
    attempts: positiveInteger(env.HEALTH_CHECK_ATTEMPTS, 3, 'HEALTH_CHECK_ATTEMPTS'),
    timeoutMs: positiveInteger(env.HEALTH_CHECK_TIMEOUT_MS, 15_000, 'HEALTH_CHECK_TIMEOUT_MS'),
    fetchImpl: fetch,
  }
  const results = (await Promise.all(targets.map((target) => checkTarget(target, options)))).flat()
  const lines = results.map(({ targetName, name, url, ok, detail, durationMs }) =>
    `${targetName} · ${name} · ${url} — ${ok ? 'PASS' : 'FAIL'} (${durationMs}ms) — ${detail}`.replace(/[\r\n]+/g, ' '),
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
