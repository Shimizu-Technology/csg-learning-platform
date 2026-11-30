import { expect, test } from '@playwright/test'

const storageKey = 'csg-learn:school-invitation'
const slug = 'actualize'
const token = 'fake/token+=--signature'
const query = new URLSearchParams({ school: slug, invite: token })
const invalid = 'This invitation is invalid, has expired, or has already been used.'
const signedInUser = {
  id: 41, clerk_id: 'fake-clerk-user', role: 'student', email: 'invitee@example.test', full_name: 'Invitee Example',
  community_policy: { version: 'test', accepted: false },
}

test.beforeEach(async ({ context, baseURL }) => {
  await context.route('**/*', (route) => {
    const url = new URL(route.request().url())
    if (url.origin !== baseURL) return route.abort()
    if (url.pathname === '/api/v1/cohorts/accessible') return route.fulfill({ json: { cohorts: [] } })
    if (url.pathname.startsWith('/api/')) return route.fulfill({ json: {} })
    return route.continue()
  })
})

for (const flow of [
  { path: `/school-invitation?${query}&__clerk_ticket=existing`, action: 'Complete fake sign-in', landing: '/sign-in' },
  { path: `/sign-in?${query}&__clerk_ticket=synthetic&__clerk_status=sign_up`, action: 'Complete fake sign-up', landing: '/sign-up' },
]) {
  test(`school invitation survives ${flow.action.toLowerCase()} and is cleared after redemption`, async ({ page }) => {
    await page.route('**/api/v1/sessions', (route) => route.fulfill({
      json: { user: signedInUser, school: { slug, id: 42 }, enrollments: [] },
    }))
    await page.goto(flow.path)
    await expect(page.getByRole('button', { name: flow.action })).toBeVisible()
    expect(new URL(page.url()).pathname).toBe(flow.landing)
    expect(new URL(page.url()).searchParams.has('invite')).toBe(false)
    expect(await page.evaluate((key) => sessionStorage.getItem(key), storageKey)).toEqual(query.toString())

    const request = page.waitForRequest((request) => request.url().endsWith('/api/v1/sessions'))
    await page.getByRole('button', { name: flow.action }).click()
    expect((await request).headers()).toMatchObject({
      authorization: 'Bearer fake-clerk-token',
      'x-school-slug': slug,
      'x-school-invite': token,
    })
    expect((await request).method()).toBe('POST')
    await expect.poll(() => page.evaluate((key) => sessionStorage.getItem(key), storageKey)).toBeNull()
  })
}

test('shows recovery when the school rejects an expired or previously used link', async ({ page }) => {
  await page.route('**/api/v1/sessions', (route) => route.request().headers()['x-school-invite']
    ? route.fulfill({ status: 403, json: { error: invalid, code: 'school_invite_invalid' } })
    : route.fulfill({ json: { user: signedInUser, enrollments: [] } }))
  const requests: Array<Record<string, string>> = []
  page.on('request', (request) => {
    if (request.url().endsWith('/api/v1/sessions')) requests.push(request.headers())
  })
  await page.goto(`/sign-in?${query}`)
  await page.getByRole('button', { name: 'Complete fake sign-in' }).click()
  await expect(page.getByText('This invite link has expired or was already used')).toBeVisible()
  await expect(page).toHaveURL(/dashboard/)
  await expect(page.getByRole('heading', { name: /our community guidelines/i })).toBeVisible()
  expect(requests).toHaveLength(2)
  expect(requests[0]['x-school-invite']).toBe(token)
  expect(requests[1]).not.toHaveProperty('x-school-invite')
  await expect.poll(() => page.evaluate((key) => sessionStorage.getItem(key), storageKey)).toBeNull()
})
