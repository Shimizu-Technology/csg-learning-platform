// Revoke the DEVELOPMENT Clerk invitations that up.sh --clerk-invites created (scene 4.1 proof).
// Usage: JAY_REPO=... JAY_STATE=... node revoke-invites.mjs --clerk-env-file <file>
// Reads $JAY_STATE/clerk-invitations.jsonl, revokes each pending id, then confirms that no
// pending invitation remains for those addresses. Prints ids and statuses only, never keys.
import { readFileSync, writeFileSync, existsSync, unlinkSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const repo = process.env.JAY_REPO || new URL('../../wt-jay-harness', import.meta.url).pathname
const state = process.env.JAY_STATE || `${repo}/.qa-local/jay`
const { resolveKeys, assertInstance, clerkClient } = await import(pathToFileURL(`${repo}/scripts/qa/native-fixture-clerk.mjs`))
const files = process.argv.slice(2).filter((arg, index, all) => all[index - 1] === '--clerk-env-file')
const { secretKey, issuer } = resolveKeys(process.env, files)
const client = clerkClient(secretKey)
const call = async (method, path, body) => {
  try { return await client(method, path, body) } catch (error) {
    throw new Error(`Development Clerk request failed: ${method} ${path.split('?')[0]} ${String(error.message).replaceAll(secretKey, '[redacted]').slice(0, 200)}`)
  }
}
await assertInstance(call, issuer)
const log = `${state}/clerk-invitations.jsonl`
const rows = existsSync(log) ? readFileSync(log, 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line)) : []
const results = []
for (const row of rows.filter(row => row.invitation_id)) {
  if (!/\+clerk_test@example\.com$/.test(row.email)) throw new Error('Refusing to touch a non-test invitation')
  const listed = await call('GET', `/invitations?query=${encodeURIComponent(row.email)}&limit=50`)
  const list = Array.isArray(listed) ? listed : listed?.data || []
  const found = list.find(invitation => invitation.id === row.invitation_id)
  let status = found?.status ?? 'not_found'
  if (status === 'pending') status = (await call('POST', `/invitations/${row.invitation_id}/revoke`)).status
  const after = await call('GET', `/invitations?query=${encodeURIComponent(row.email)}&status=pending&limit=50`)
  const pending = (Array.isArray(after) ? after : after?.data || []).map(invitation => invitation.id)
  results.push({ email: row.email, invitation_id: row.invitation_id, status_after: status, pending_for_email: pending })
}
console.log(JSON.stringify({ checked_at: new Date().toISOString(), results }, null, 2))
if (results.every(result => result.status_after !== 'pending' && result.pending_for_email.length === 0) && existsSync(log)) unlinkSync(log)
