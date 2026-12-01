import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createPublicKey, createVerify } from 'node:crypto'
import {
  PERSONAS, assertInstance, checkKeys, clerkClient, deleteUsers, ensureUsers, issuerFromPublishableKey, offlineState, parseEnvFile,
  resolveKeys, signOfflineToken, verify,
} from './native-fixture-clerk.mjs'

const pk = host => `pk_test_${Buffer.from(`${host}$`).toString('base64')}`
const DEV_PK = pk('quiet-heron-12.clerk.accounts.dev')
const DEV_SK = 'sk_test_synthetic_not_a_real_key'

test('derives the development issuer from a pk_test key', () => {
  assert.equal(issuerFromPublishableKey(DEV_PK), 'https://quiet-heron-12.clerk.accounts.dev')
})

test('refuses production keys and production Frontend API hosts', () => {
  assert.throws(() => checkKeys('sk_live_abc', DEV_PK), /production/)
  assert.throws(() => checkKeys(DEV_SK, 'pk_live_abc'), /production/)
  assert.throws(() => checkKeys('rk_test_abc', DEV_PK), /development key/)
  assert.throws(() => checkKeys(DEV_SK, pk('clerk.learn.example.com')), /not for a development/)
  assert.throws(() => checkKeys(undefined, DEV_PK), /Need a development Clerk secret key/)
})

test('reads keys from env files without letting files override the environment', () => {
  const files = { a: 'CLERK_DEVELOPMENT_SECRET_KEY="sk_test_from_file"\nexport VITE_CLERK_PUBLISHABLE_KEY=' + DEV_PK }
  const fromFile = resolveKeys({}, ['a'], path => files[path])
  assert.equal(fromFile.secretKey, 'sk_test_from_file')
  assert.equal(fromFile.issuer, 'https://quiet-heron-12.clerk.accounts.dev')
  assert.equal(resolveKeys({ NATIVE_QA_CLERK_SECRET_KEY: DEV_SK }, ['a'], path => files[path]).secretKey, DEV_SK)
})

test('the environment wins over a file even when the file uses a higher-priority name', () => {
  const files = { a: `NATIVE_QA_CLERK_SECRET_KEY=sk_test_from_file\nNATIVE_QA_CLERK_PUBLISHABLE_KEY=${DEV_PK}`, b: 'CLERK_SECRET_KEY=sk_test_second_file' }
  const keys = resolveKeys({ CLERK_SECRET_KEY: DEV_SK }, ['a', 'b'], path => files[path])
  assert.equal(keys.secretKey, DEV_SK)
  assert.equal(resolveKeys({}, ['b', 'a'], path => files[path]).secretKey, 'sk_test_second_file')
})

test('trailing whitespace does not defeat quote stripping', () => {
  assert.deepEqual(parseEnvFile('A="sk_test_quoted"   \nB = \'pk_test_x\'\t\nC=plain  '), { A: 'sk_test_quoted', B: 'pk_test_x', C: 'plain' })
})

const PUBLIC_JWKS = { keys: [{ kid: 'ins_dev_key', kty: 'RSA' }] }

function fakeClerk({ environment = 'development', existing = {}, backendKid = 'ins_dev_key' } = {}) {
  const calls = []
  const bodies = []
  const users = { ...existing }
  const fetchImpl = async (url, init = {}) => {
    if (url === 'https://quiet-heron-12.clerk.accounts.dev/.well-known/jwks.json') {
      calls.push('GET public jwks')
      return { ok: true, status: 200, json: async () => PUBLIC_JWKS }
    }
    const path = url.replace('https://api.clerk.com/v1', '')
    calls.push(`${init.method} ${path.split('?')[0]}`)
    assert.equal(init.headers.Authorization, `Bearer ${DEV_SK}`)
    let body = null
    if (path === '/instance') body = { environment_type: environment }
    else if (path === '/jwks') body = { keys: [{ kid: backendKid, kty: 'RSA' }] }
    else if (init.method === 'GET' && path.startsWith('/users?')) {
      const email = decodeURIComponent(path.split('email_address=')[1])
      body = Object.values(users).filter(user => user.email === email)
    } else if (init.method === 'POST' && path === '/users') {
      const input = JSON.parse(init.body)
      bodies.push(input)
      const user = { id: `user_${Object.keys(users).length + 1}`, email: input.email_address[0], external_id: input.external_id }
      users[user.id] = user
      body = user
    } else if (init.method === 'PATCH') {
      const id = path.split('/')[2]
      bodies.push(JSON.parse(init.body))
      users[id].external_id = JSON.parse(init.body).external_id
      body = users[id]
    } else if (init.method === 'DELETE') {
      delete users[path.split('/')[2]]
      body = { deleted: true }
    }
    return { ok: true, status: 200, text: async () => JSON.stringify(body) }
  }
  return { calls, bodies, users, fetchImpl, call: clerkClient(DEV_SK, fetchImpl) }
}

test('creates missing users once and reuses them on the next run', async () => {
  const clerk = fakeClerk()
  const first = await ensureUsers(clerk.call)
  assert.deepEqual(Object.keys(first), PERSONAS.map(p => p.key))
  assert.equal(first.dual.railsId, 9)
  const second = await ensureUsers(clerk.call)
  assert.deepEqual(second, first)
  assert.equal(clerk.calls.filter(c => c === 'POST /users').length, PERSONAS.length)
})

test('repairs a drifted external_id instead of creating a duplicate', async () => {
  const clerk = fakeClerk({ existing: { user_x: { id: 'user_x', email: PERSONAS[0].email, external_id: '77' } } })
  const users = await ensureUsers(clerk.call)
  assert.equal(users.learner.clerkUserId, 'user_x')
  assert.equal(clerk.users.user_x.external_id, '3')
})

test('refuses a production Clerk instance before any user call', async () => {
  const clerk = fakeClerk({ environment: 'production' })
  await assert.rejects(ensureUsers(clerk.call), /environment_type=production/)
  assert.deepEqual(clerk.calls, ['GET /instance'])
})

test('deletes only fixture users that still match the recorded Clerk ID', async () => {
  const clerk = fakeClerk()
  const users = await ensureUsers(clerk.call)
  assert.deepEqual(await deleteUsers(clerk.call, { users }), PERSONAS.map(p => p.key))
  assert.equal(Object.keys(clerk.users).length, 0)
  await assert.rejects(deleteUsers(clerk.call, { users: { other: { email: 'someone@example.com', clerkUserId: 'user_1' } } }), /non-fixture/)
})

test('offline tokens verify against the published offline JWKS', () => {
  const state = offlineState()
  const token = signOfflineToken(state, state.users.learner.clerkUserId, 1_000)
  const [header, payload, signature] = token.split('.')
  const key = createPublicKey({ key: state.jwks.keys[0], format: 'jwk' })
  assert.ok(createVerify('RSA-SHA256').update(`${header}.${payload}`).verify(key, Buffer.from(signature, 'base64url')))
  const claims = JSON.parse(Buffer.from(payload, 'base64url').toString())
  assert.equal(claims.iss, 'https://native-qa.clerk.invalid')
  assert.equal(claims.sub, 'user_nativeqa_learner')
  assert.equal(claims.exp, 1_300)
  assert.equal(JSON.parse(Buffer.from(header, 'base64url').toString()).kid, state.jwks.keys[0].kid)
})

test('accepts a secret key whose instance signs for the publishable key issuer', async () => {
  const clerk = fakeClerk()
  assert.deepEqual(await assertInstance(clerk.call, 'https://quiet-heron-12.clerk.accounts.dev', clerk.fetchImpl), PUBLIC_JWKS)
})

test('refuses a secret key from a different instance than the publishable key', async () => {
  const clerk = fakeClerk({ backendKid: 'ins_other_key' })
  await assert.rejects(assertInstance(clerk.call, 'https://quiet-heron-12.clerk.accounts.dev', clerk.fetchImpl), /different Clerk instances/)
})

test('verify checks the instance before minting any session', async () => {
  const users = Object.fromEntries(PERSONAS.map(p => [p.key, { clerkUserId: `user_${p.key}`, email: p.email, railsId: p.railsId }]))
  const state = { mode: 'clerk', issuer: 'https://quiet-heron-12.clerk.accounts.dev', users }
  const production = fakeClerk({ environment: 'production' })
  await assert.rejects(verify(state, 'http://127.0.0.1:9', 'off', production.call, production.fetchImpl), /environment_type=production/)
  assert.deepEqual(production.calls, ['GET /instance'])
  const other = fakeClerk({ backendKid: 'ins_other_key' })
  await assert.rejects(verify(state, 'http://127.0.0.1:9', 'off', other.call, other.fetchImpl), /different Clerk instances/)
  assert.ok(!other.calls.includes('POST /sessions'))
})

test('a run password is set on new users and reset on existing ones', async () => {
  const clerk = fakeClerk()
  await ensureUsers(clerk.call, 'run-one-password-xxxxxxxx')
  assert.ok(clerk.bodies.every(body => body.password === 'run-one-password-xxxxxxxx' && body.skip_password_checks === true))
  clerk.bodies.length = 0
  await ensureUsers(clerk.call, 'run-two-password-xxxxxxxx')
  assert.equal(clerk.bodies.length, PERSONAS.length)
  assert.ok(clerk.bodies.every(body => body.password === 'run-two-password-xxxxxxxx'))
  assert.ok(PERSONAS.some(p => p.key === 'observer' && p.railsId === 10))
})
