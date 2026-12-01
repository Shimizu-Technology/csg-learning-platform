// Clerk and verification helper for scripts/qa/native-fixture.
//
// Development Clerk only. Secret keys are read from the environment or a local
// env file, checked, and never printed or written to disk. The state file this
// writes (under ignored .qa-local/) holds public data: the issuer, the public
// JWKS, Clerk user IDs and synthetic test emails. Offline mode also stores a
// throwaway private key for a synthetic issuer that only the local API trusts.
import { generateKeyPairSync, createSign, randomUUID } from 'node:crypto'
import { chmodSync, readFileSync, writeFileSync } from 'node:fs'

export const OFFLINE_ISSUER = 'https://native-qa.clerk.invalid'
const CLERK_API = 'https://api.clerk.com/v1'

// One source of truth for the personas. Rails IDs 1-3 come from scripts/qa/seed.rb;
// 9 is added by native-fixture-seed.rb. Emails use Clerk test mode
// (+clerk_test): code 424242 signs in and no email is sent.
export const PERSONAS = [
  { key: 'learner', railsId: 3, email: 'hafa-native-learner+clerk_test@example.com', firstName: 'Native', lastName: 'Learner',
    csgRole: 'student', partD: 'CSG parity: Today, lesson, submission, DM, Profile, sign-out' },
  { key: 'instructor', railsId: 2, email: 'hafa-native-instructor+clerk_test@example.com', firstName: 'Native', lastName: 'Instructor',
    csgRole: 'instructor', partD: 'Presence on assigned cohorts; DM reply to the learner' },
  { key: 'admin', railsId: 1, email: 'hafa-native-admin+clerk_test@example.com', firstName: 'Native', lastName: 'Admin',
    csgRole: 'admin', partD: 'Presence on the admin stream' },
  { key: 'dual', railsId: 9, email: 'hafa-native-dual+clerk_test@example.com', firstName: 'Native', lastName: 'Dual',
    csgRole: 'instructor', otherSchool: { slug: 'actualize-demo', role: 'admin' }, partD: 'School switch: CSG instructor and actualize-demo admin' },
  // Observers (#437) only exist in activated schools: flag off, sign-in is denied.
  { key: 'observer', railsId: 10, email: 'hafa-native-observer+clerk_test@example.com', firstName: 'Native', lastName: 'Observer',
    csgRole: null, otherSchool: { slug: 'actualize-demo', role: 'observer' }, partD: 'Read-only school overview (flag on only)' },
]
const FIXTURE_EMAILS = new Set(PERSONAS.map(p => p.email))

const SECRET_NAMES = ['NATIVE_QA_CLERK_SECRET_KEY', 'CLERK_DEVELOPMENT_SECRET_KEY', 'CLERK_SECRET_KEY']
const PUBLISHABLE_NAMES = ['NATIVE_QA_CLERK_PUBLISHABLE_KEY', 'EXPO_PUBLIC_CLERK_PUBLISHABLE_KEY', 'VITE_CLERK_PUBLISHABLE_KEY', 'CLERK_PUBLISHABLE_KEY']

export function parseEnvFile(text) {
  const values = {}
  for (const line of text.split(/\r?\n/)) {
    const match = line.match(/^\s*(?:export\s+)?([A-Z0-9_]+)\s*=(.*)$/)
    if (!match) continue
    values[match[1]] = match[2].trim().replace(/^(['"])(.*)\1$/, '$2')
  }
  return values
}

// Source first, then name: any accepted name in the environment wins over every
// file; among files, the first file given wins; within one source, names are
// tried in the order listed above.
export function resolveKeys(env, files = [], read = path => readFileSync(path, 'utf8')) {
  const sources = [env, ...files.map(file => parseEnvFile(read(file)))]
  const pick = names => sources.map(source => names.map(name => source[name]).find(Boolean)).find(Boolean)
  return checkKeys(pick(SECRET_NAMES), pick(PUBLISHABLE_NAMES))
}

export function checkKeys(secretKey, publishableKey) {
  if (!secretKey || !publishableKey) {
    throw new Error(`Need a development Clerk secret key (${SECRET_NAMES.join(' or ')}) and publishable key (${PUBLISHABLE_NAMES.join(' or ')}), from the environment or --clerk-env-file`)
  }
  if (secretKey.startsWith('sk_live_') || publishableKey.startsWith('pk_live_')) throw new Error('Refusing a production Clerk key')
  if (!secretKey.startsWith('sk_test_')) throw new Error('The Clerk secret key must be a development key (sk_test_)')
  return { secretKey, publishableKey, issuer: issuerFromPublishableKey(publishableKey) }
}

export function issuerFromPublishableKey(publishableKey) {
  if (!publishableKey.startsWith('pk_test_')) throw new Error('The Clerk publishable key must be a development key (pk_test_)')
  const host = Buffer.from(publishableKey.slice('pk_test_'.length), 'base64').toString('utf8').replace(/\$$/, '')
  // Development instances use a *.clerk.accounts.dev Frontend API. A custom
  // domain means a production instance, which this fixture never touches.
  if (!/^[a-z0-9-]+(\.[a-z0-9-]+)*\.clerk\.accounts\.dev$/.test(host)) throw new Error('The publishable key is not for a development Clerk instance')
  return `https://${host}`
}

export function clerkClient(secretKey, fetchImpl = fetch) {
  return async function call(method, path, body) {
    const response = await fetchImpl(`${CLERK_API}${path}`, {
      method,
      headers: { Authorization: `Bearer ${secretKey}`, 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    })
    const text = await response.text()
    if (!response.ok) throw new Error(`Clerk ${method} ${path.split('?')[0]} failed: HTTP ${response.status} ${text.slice(0, 300)}`)
    return text ? JSON.parse(text) : null
  }
}

export async function assertDevelopmentInstance(call) {
  const instance = await call('GET', '/instance')
  if (instance?.environment_type !== 'development') throw new Error(`Refusing Clerk instance with environment_type=${instance?.environment_type}`)
}

// The secret key and the publishable key must belong to the same instance.
// GET /v1/instance does not report the instance's Frontend API host, so compare
// signing keys instead: the Backend API's JWKS (authenticated with the secret
// key) must share a key ID with the public JWKS of the publishable key's issuer.
// Returns the public JWKS for the API server.
export async function assertInstance(call, issuer, fetchImpl = fetch) {
  await assertDevelopmentInstance(call)
  const publicJwks = await fetchJwks(issuer, fetchImpl)
  const backendJwks = await call('GET', '/jwks')
  const backendKids = new Set((backendJwks?.keys || []).map(key => key.kid))
  if (!publicJwks.keys.some(key => backendKids.has(key.kid))) {
    throw new Error('The secret key and the publishable key belong to different Clerk instances')
  }
  return publicJwks
}

// Idempotent: find by email, create if missing, and keep external_id on the
// Rails user ID (the API uses it to match a verified profile). With a password,
// every persona's password is (re)set to it, so each run has its own.
export async function ensureUsers(call, password) {
  await assertDevelopmentInstance(call)
  const users = {}
  for (const persona of PERSONAS) {
    const found = await call('GET', `/users?email_address=${encodeURIComponent(persona.email)}`)
    let user = Array.isArray(found) ? found[0] : undefined
    if (!user) {
      user = await call('POST', '/users', {
        email_address: [persona.email], first_name: persona.firstName, last_name: persona.lastName,
        external_id: String(persona.railsId),
        ...(password ? { password, skip_password_checks: true } : { skip_password_requirement: true }),
      })
    } else if (user.external_id !== String(persona.railsId) || password) {
      user = await call('PATCH', `/users/${user.id}`, {
        external_id: String(persona.railsId), ...(password ? { password, skip_password_checks: true } : {}),
      })
    }
    users[persona.key] = { clerkUserId: user.id, email: persona.email, railsId: persona.railsId }
  }
  return users
}

export async function deleteUsers(call, state) {
  await assertDevelopmentInstance(call)
  const deleted = []
  for (const [key, user] of Object.entries(state.users)) {
    if (!FIXTURE_EMAILS.has(user.email)) throw new Error(`Refusing to delete non-fixture user ${key}`)
    const current = await call('GET', `/users?email_address=${encodeURIComponent(user.email)}`)
    for (const match of current || []) {
      if (match.id !== user.clerkUserId) continue
      await call('DELETE', `/users/${match.id}`)
      deleted.push(key)
    }
  }
  return deleted
}

export async function fetchJwks(issuer, fetchImpl = fetch) {
  const response = await fetchImpl(`${issuer}/.well-known/jwks.json`)
  if (!response.ok) throw new Error(`JWKS fetch failed: HTTP ${response.status}`)
  const jwks = await response.json()
  if (!Array.isArray(jwks.keys) || jwks.keys.length === 0) throw new Error('JWKS has no keys')
  return jwks
}

export function offlineState() {
  const { publicKey, privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 })
  const kid = `native-qa-${randomUUID()}`
  const jwk = { ...publicKey.export({ format: 'jwk' }), kid, alg: 'RS256', use: 'sig' }
  const users = Object.fromEntries(PERSONAS.map(p => [p.key, { clerkUserId: `user_nativeqa_${p.key}`, email: p.email, railsId: p.railsId }]))
  return {
    mode: 'offline', issuer: OFFLINE_ISSUER, jwks: { keys: [jwk] }, users,
    offlineKey: { kid, pem: privateKey.export({ format: 'pem', type: 'pkcs8' }) },
  }
}

export function signOfflineToken(state, clerkUserId, now = Math.floor(Date.now() / 1000)) {
  const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url')
  const header = encode({ alg: 'RS256', typ: 'JWT', kid: state.offlineKey.kid })
  const payload = encode({ iss: state.issuer, sub: clerkUserId, sid: `sess_nativeqa_${randomUUID()}`, iat: now, nbf: now - 5, exp: now + 300 })
  const signature = createSign('RSA-SHA256').update(`${header}.${payload}`).sign(state.offlineKey.pem).toString('base64url')
  return `${header}.${payload}.${signature}`
}

// A real Clerk session token for a development test user. The session is
// revoked after the check. Clerk only allows this endpoint on development instances.
async function withClerkToken(call, clerkUserId, use) {
  const session = await call('POST', '/sessions', { user_id: clerkUserId })
  try {
    const { jwt } = await call('POST', `/sessions/${session.id}/tokens`)
    return await use(jwt)
  } finally {
    await call('POST', `/sessions/${session.id}/revoke`).catch(() => undefined)
  }
}

async function api(base, path, token, { method = 'GET', school } = {}) {
  const headers = { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }
  if (school) headers['X-School-Slug'] = school
  const response = await fetch(`${base}${path}`, { method, headers })
  const body = await response.json().catch(() => ({}))
  return { status: response.status, body }
}

// Same handshake as mobile/src/lib/cable.ts: token in the query, Origin set to
// the API origin, then subscribe to one channel and report confirm or reject.
async function cableSubscribe(base, cableToken, channel) {
  const url = `${base.replace(/^http/, 'ws')}/cable?token=${encodeURIComponent(cableToken)}`
  const socket = new WebSocket(url, { headers: { Origin: base } })
  const identifier = JSON.stringify({ channel })
  return await new Promise(resolve => {
    const timer = setTimeout(() => { socket.close(); resolve('timeout') }, 8000)
    socket.onopen = () => socket.send(JSON.stringify({ command: 'subscribe', identifier }))
    socket.onmessage = ({ data }) => {
      const message = JSON.parse(String(data))
      if (message.type === 'confirm_subscription' || message.type === 'reject_subscription') {
        clearTimeout(timer); socket.close(); resolve(message.type)
      } else if (message.type === 'disconnect') {
        clearTimeout(timer); socket.close(); resolve(`disconnect:${message.reason}`)
      }
    }
    socket.onerror = () => { clearTimeout(timer); resolve('error') }
  })
}

async function verifyObserver(base, schools, token, check) {
  const session = await api(base, '/api/v1/sessions', token, { method: 'POST' })
  if (schools !== 'on') {
    check('observer', 'flag off: sign-in denied', session.status === 403 && session.body.code === 'account_not_authorized',
      `HTTP ${session.status} ${session.body.code}`)
    return
  }
  check('observer', 'session', session.status === 200 && session.body.user?.id === 10 && session.body.user?.role === 'observer'
    && session.body.user?.is_staff === false && session.body.school?.slug === 'actualize-demo' && (session.body.enrollments || []).length === 0,
  `HTTP ${session.status}, user ${session.body.user?.id} role ${session.body.user?.role} staff ${session.body.user?.is_staff} school ${session.body.school?.slug}`)
  const cohorts = await api(base, '/api/v1/cohorts', token, { school: 'actualize-demo' })
  const list = Array.isArray(cohorts.body) ? cohorts.body : cohorts.body.cohorts || []
  check('observer', 'read-only cohorts', cohorts.status === 200 && list.some(c => c.name === 'Actualize Demo Cohort'),
    `HTTP ${cohorts.status} [${list.map(c => c.name)}]`)
  const cable = await api(base, '/api/v1/cable_token', token, { method: 'POST', school: 'actualize-demo' })
  check('observer', 'no Cable or presence', cable.status === 403 && cable.body.code === 'observer_read_only', `HTTP ${cable.status} ${cable.body.code}`)
}

const schoolSlugs = body => (body.schools || body.available_schools || []).map(s => s.slug).sort()

export async function verify(state, base, schools, call, fetchImpl = fetch) {
  // Re-check the instance before minting any session (POST /sessions).
  if (state.mode === 'clerk') await assertInstance(call, state.issuer, fetchImpl)
  const results = []
  const check = (persona, name, ok, detail) => results.push({ persona, check: name, ok: Boolean(ok), detail })
  const withToken = (user, use) => state.mode === 'offline'
    ? use(signOfflineToken(state, user.clerkUserId))
    : withClerkToken(call, user.clerkUserId, use)

  for (const persona of PERSONAS) {
    const user = state.users[persona.key]
    if (persona.key === 'observer') {
      await withToken(user, token => verifyObserver(base, schools, token, check))
      continue
    }
    await withToken(user, async token => {
      const school = schools === 'on' && persona.key === 'dual' ? 'csg' : undefined
      const session = await api(base, '/api/v1/sessions', token, { method: 'POST', school })
      check(persona.key, 'session', session.status === 200 && session.body.user?.id === persona.railsId,
        `HTTP ${session.status}, user ${session.body.user?.id ?? session.body.code ?? session.body.error}`)
      // Flag on, CSG rows keep school_id NULL as production does before its
      // ownership backfill, so CSG enrollments only appear flag off.
      if (persona.key === 'learner' && schools !== 'on') {
        check(persona.key, 'enrollment', (session.body.enrollments || []).length > 0, `${(session.body.enrollments || []).length} enrollment(s)`)
      }
      if (schools === 'on') {
        if (persona.key === 'dual') {
          const bare = await api(base, '/api/v1/sessions', token, { method: 'POST' })
          check('dual', 'selection required without a school', bare.status === 403 && bare.body.code === 'school_selection_required'
            && schoolSlugs(bare.body).join(',') === 'actualize-demo,csg', `HTTP ${bare.status} ${bare.body.code} [${schoolSlugs(bare.body)}]`)
          const other = await api(base, '/api/v1/sessions', token, { method: 'POST', school: 'actualize-demo' })
          check('dual', 'session in actualize-demo', other.status === 200 && other.body.school?.slug === 'actualize-demo'
            && other.body.school?.time_zone === 'America/Chicago',
            `HTTP ${other.status} school ${other.body.school?.slug ?? other.body.code} ${other.body.school?.time_zone ?? ''}, community policy accepted=${other.body.user?.community_policy?.accepted}`)
          check('dual', 'both schools listed', schoolSlugs(session.body).join(',') === 'actualize-demo,csg', `[${schoolSlugs(session.body)}]`)
          const mine = await api(base, '/api/v1/my_schools', token, { school: 'csg' })
          check('dual', 'my_schools', mine.status === 200, `HTTP ${mine.status}`)
          const otherCable = await api(base, '/api/v1/cable_token', token, { method: 'POST', school: 'actualize-demo' })
          const otherPresence = otherCable.status === 200 ? await cableSubscribe(base, otherCable.body.token, 'PresenceChannel') : `HTTP ${otherCable.status}`
          check('dual', 'PresenceChannel in actualize-demo', otherPresence === 'confirm_subscription', otherPresence)
        } else {
          check(persona.key, 'CSG session', session.body.school?.slug === 'csg', `school ${session.body.school?.slug}`)
        }
      }
      const cable = await api(base, '/api/v1/cable_token', token, { method: 'POST', school })
      if (cable.status !== 200) { check(persona.key, 'cable token', false, `HTTP ${cable.status}`); return }
      const presence = await cableSubscribe(base, cable.body.token, 'PresenceChannel')
      const staff = persona.csgRole !== 'student'
      check(persona.key, 'PresenceChannel', presence === (staff ? 'confirm_subscription' : 'reject_subscription'), presence)
    })
  }
  return results
}

async function main() {
  const [command, ...args] = process.argv.slice(2)
  const option = name => { const index = args.indexOf(name); return index >= 0 ? args[index + 1] : undefined }
  const files = args.flatMap((arg, index) => arg === '--clerk-env-file' ? [args[index + 1]] : [])
  const out = option('--out')
  const statePath = option('--state')
  if (command === 'offline') {
    writeFileSync(out, JSON.stringify(offlineState(), null, 2), { mode: 0o600 })
    chmodSync(out, 0o600)
    return
  }
  const state = statePath ? JSON.parse(readFileSync(statePath, 'utf8')) : null
  const keys = command === 'verify' && state?.mode === 'offline' ? null : resolveKeys(process.env, files)
  const call = keys && clerkClient(keys.secretKey)
  if (command === 'clerk') {
    const jwks = await assertInstance(call, keys.issuer)
    // Generated per run by the launcher; stored only in the 0600 state file.
    const password = process.env.NATIVE_QA_PERSONA_PASSWORD
    if (!password || password.length < 16) throw new Error('NATIVE_QA_PERSONA_PASSWORD (from the launcher) is missing')
    const users = await ensureUsers(call, password)
    writeFileSync(out, JSON.stringify({ mode: 'clerk', issuer: keys.issuer, publishableKey: keys.publishableKey, jwks, users, password }, null, 2), { mode: 0o600 })
    chmodSync(out, 0o600)
    console.log(`Development Clerk users ready on ${keys.issuer}: ${Object.keys(users).join(', ')}`)
  } else if (command === 'delete-users') {
    if (keys.issuer !== state.issuer) throw new Error('Keys are for a different Clerk instance than the fixture state')
    await assertInstance(call, keys.issuer)
    console.log(`Deleted development Clerk users: ${(await deleteUsers(call, state)).join(', ') || 'none'}`)
  } else if (command === 'verify') {
    if (keys && keys.issuer !== state.issuer) throw new Error('Keys are for a different Clerk instance than the fixture state')
    const results = await verify(state, option('--api'), option('--schools'), call)
    for (const row of results) console.log(`${row.ok ? 'PASS' : 'FAIL'}  ${row.persona.padEnd(10)} ${row.check}: ${row.detail}`)
    if (out) writeFileSync(out, JSON.stringify({ mode: state.mode, schools: option('--schools'), results }, null, 2))
    if (results.some(row => !row.ok)) process.exitCode = 1
  } else {
    throw new Error('Usage: native-fixture-clerk.mjs offline|clerk|delete-users|verify')
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().catch(error => { console.error(error.message); process.exit(1) })
}
