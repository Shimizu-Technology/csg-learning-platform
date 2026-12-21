import { randomBytes } from 'node:crypto'
import { writeFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const helper = pathToFileURL(`${process.env.JAY_REPO}/scripts/qa/native-fixture-clerk.mjs`)
const { resolveKeys, assertInstance, clerkClient } = await import(helper)
const { secretKey, publishableKey, issuer } = resolveKeys(process.env, process.argv.slice(2))
const client = clerkClient(secretKey)
const call = async (method, path, body) => {
  try {
    return await client(method, path, body)
  } catch {
    throw new Error(`Development Clerk request failed: ${method} ${path.split('?')[0]}`)
  }
}
const jwks = await assertInstance(call, issuer)
const password = randomBytes(24).toString('base64url')
const names = { admin1: ['Admin', '1'], instructor1: ['Instructor', '1'], wren: ['Wren'],
  tamsin: ['Tamsin'], bram: ['Bram'], odette: ['Odette'], observer1: ['Observer', '1'] }
const users = {}
for (const [handle, [first_name, last_name]] of Object.entries(names)) {
  const email = `hafa-jay-${handle}+clerk_test@example.com`
  const external_id = `hafa-jay-demo-${handle}`
  const found = await call('GET', `/users?email_address=${encodeURIComponent(email)}`)
  if (found.length > 1 || (found[0] && found[0].external_id !== external_id)) {
    throw new Error(`Refusing to modify an unexpected Clerk user for ${handle}`)
  }
  const values = { first_name, last_name, external_id, password, skip_password_checks: true }
  const user = found[0]
    ? await call('PATCH', `/users/${found[0].id}`, values)
    : await call('POST', '/users', { ...values, email_address: [email] })
  users[handle] = { id: user.id, email }
}
writeFileSync(`${process.env.JAY_STATE}/clerk.json`, JSON.stringify({ mode: 'clerk', jwks, issuer, publishableKey, users, password }), { mode: 0o600 })
