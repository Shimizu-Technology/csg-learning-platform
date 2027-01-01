import { existsSync, writeFileSync } from 'node:fs'
import { expect, test } from '@playwright/test'

// Exercise the production SDK with fake Clerk and local files. Nothing leaves
// the browser, including requests to the canonical public host or PostHog.
const origin = 'https://learn.codeschoolofguam.com'
const schools = [{ slug: 'csg', id: 1, name: 'Code School of Guam' }, { slug: 'actualize', id: 2, name: 'Actualize' }]

for (const scenario of ['csg', 'actualize', 'redirect']) {
  test(scenario, async ({ page, context }, info) => {
    const requests: { method: string; host: string; path: string }[] = []
    let sessions = 0
    let sdkLoads = 0
    await context.addInitScript(signedIn => {
      // The SDK otherwise suppresses events from automated browsers.
      Object.defineProperty(navigator, 'webdriver', { get: () => false })
      Object.defineProperty(navigator, 'userAgentData', { get: () => undefined })
      if (signedIn) sessionStorage.setItem('fake-clerk-signed-in', 'yes')
    }, scenario !== 'redirect')
    await context.route('**/*', route => {
      const request = route.request()
      const url = new URL(request.url())
      const path = url.pathname
      if (url.hostname.endsWith('.posthog.com')) {
        requests.push({ method: request.method(), host: url.hostname, path })
        if (path.endsWith('.js')) return route.fulfill({ contentType: 'application/javascript', body: '/* intercepted */' })
        return route.fulfill({ headers: { 'access-control-allow-origin': '*' }, json: { status: 1, featureFlags: {}, sessionRecording: false } })
      }
      if (url.origin !== origin) return route.abort()
      if (path === '/api/v1/sessions') {
        sessions++
        const school = schools.find(item => item.slug === scenario)
        return route.fulfill({ json: {
          user: { id: 41, clerk_id: 'fake-clerk-user', role: 'student', full_name: 'Test Student', community_policy: { version: 'test', accepted: false } },
          school: { ...school, brand: { source: 'school', name: school?.name, product_name: school?.name, short_name: school?.name, abbreviation: scenario, platform_name: 'Hafa Class', support_email: 'help@example.test' } },
          schools, enrollments: [],
        } })
      }
      if (path.startsWith('/api/')) return route.fulfill({ json: { cohorts: [] } })
      if (request.resourceType() === 'document') return route.fulfill({ path: 'dist/analytics/index.html' })
      if (path.includes('/vendor-analytics-')) sdkLoads++
      const file = 'dist/analytics' + path
      return existsSync(file) ? route.fulfill({ path: file }) : route.abort()
    })

    const redirect = new URLSearchParams({ redirect_url: '/messages/dm/6?school_slug=actualize' })
    await page.goto(origin + (scenario === 'redirect' ? `/sign-in?${redirect}` : '/dashboard'))
    for (const load of [1, 2]) {
      if (load === 2) await page.reload()
      if (scenario === 'redirect') {
        await expect(page.getByRole('button', { name: 'Complete fake sign-in' })).toBeVisible()
      } else {
        await expect(page.getByRole('heading', { name: /our community guidelines/i })).toBeVisible()
      }
      // Cover the entire idle timeout, including on a negative assertion.
      await page.waitForTimeout(4500)
    }
    await page.screenshot({ path: info.outputPath('page.png') })
    writeFileSync(info.outputPath('requests.json'), JSON.stringify({ scenario, sessions, sdkLoads, requests }, null, 2))
    expect(sessions).toBe(scenario === 'redirect' ? 0 : 2)
    if (scenario === 'csg') {
      expect(requests.filter(r => r.method === 'POST' && r.path === '/e/').length).toBeGreaterThanOrEqual(2)
    } else {
      expect(sdkLoads).toBe(0)
      expect(requests).toEqual([])
    }
  })
}
