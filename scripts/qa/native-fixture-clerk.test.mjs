import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createPublicKey, createVerify } from 'node:crypto'
import {
  PERSONAS, checkKeys, clerkClient, deleteUsers, ensureUsers, issuerFromPublishableKey, offlineState, resolveKeys, signOfflineToken,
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

function fakeClerk({ environment = 'development', existing = {} } = {}) {
  const calls = []
  const users = { ...existing }
  const fetchImpl = async (url, init) => {
    const path = url.replace('https://api.clerk.com/v1', '')
    calls.push(`${init.method} ${path.split('?')[0]}`)
    assert.equal(init.headers.Authorization, `Bearer ${DEV_SK}`)
    let body = null
    if (path === '/instance') body = { environment_type: environment }
    else if (init.method === 'GET' && path.startsWith('/users?')) {
      const email = decodeURIComponent(path.split('email_address=')[1])
      body = Object.values(users).filter(user => user.email === email)
    } else if (init.method === 'POST' && path === '/users') {
      const input = JSON.parse(init.body)
      const user = { id: `user_${Object.keys(users).length + 1}`, email: input.email_address[0], external_id: input.external_id }
      users[user.id] = user
      body = user
    } else if (init.method === 'PATCH') {
      const id = path.split('/')[2]
      users[id].external_id = JSON.parse(init.body).external_id
      body = users[id]
    } else if (init.method === 'DELETE') {
      delete users[path.split('/')[2]]
      body = { deleted: true }
    }
    return { ok: true, status: 200, text: async () => JSON.stringify(body) }
  }
  return { calls, users, call: clerkClient(DEV_SK, fetchImpl) }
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
