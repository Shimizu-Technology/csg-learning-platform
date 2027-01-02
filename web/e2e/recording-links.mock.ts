import { readFile } from 'node:fs/promises'
import { test, expect } from '@playwright/test'

for (const width of [1280, 390]) {
  test(`sharing controls and isolated watch page at ${width}px`, async ({ page, baseURL }, info) => {
    await page.setViewportSize({ width, height: 844 })
    let token: string | null = null
    let version = 0
    let guest = false
    let reports = 0
    let upload = false
    let resolves = 0
    let rejectChange = 0
    const leaked: string[] = []
    const cohort = { id: 11, name: 'Private cohort', status: 'active', course_delivery: 'program' }
    await page.route('**/*', async route => {
      const req = route.request()
      const url = new URL(req.url())
      const path = url.pathname
      if (guest && (/posthog|clerk|analytics/i.test(req.url()) || (path.startsWith('/api/') && !path.includes('/public_recording/')))) leaked.push(path)
      if (url.origin !== baseURL) return route.abort()
      if (path === '/expired.webm') return route.fulfill({ status: 403 })
      if (path === '/synthetic.webm') {
        const file = await readFile(process.env.RECORDING_MOCK_VIDEO!)
        const start = Number(req.headers().range?.match(/^bytes=(\d+)-/)?.[1] || 0)
        return route.fulfill({ status: 206, body: file.subarray(start), contentType: 'video/webm',
          headers: { 'Accept-Ranges': 'bytes', 'Content-Range': `bytes ${start}-${file.length - 1}/${file.length}` } })
      }
      if (path.endsWith('/public_recording/play')) {
        expect(req.postDataJSON().token).toBe(token)
        expect(Object.keys(req.postDataJSON()).sort()).toEqual(['play_id', 'token'])
        reports++
        return route.fulfill({ status: 204 })
      }
      if (!path.startsWith('/api/')) return route.continue()
      if (path.endsWith('/sessions')) return route.fulfill({ json: {
        school: { id: 1, slug: 'csg', features: { public_recording_links: true } },
        user: { id: 12, clerk_id: 'observer-fixture', role: 'admin', is_staff: true, is_admin: true, full_name: 'Demo Admin' }, enrollments: [],
      } })
      if (path.endsWith('/cohorts/accessible')) return route.fulfill({ json: { cohorts: [cohort] } })
      if (path.endsWith('/records/recording/7/detail')) return route.fulfill({ json: { detail: {
        id: 7, type: 'recording', title: 'Private workshop', status: 'published', published_at: '2027-01-01T00:00:00Z', source: 'youtube', cohort, can_edit: true,
        lessons: [], watchers: [], students_count: 1, watchers_count: 0, completed_count: 0,
      } } })
      if (path.endsWith('/recordings/7/sharing')) {
        if (req.method() === 'PATCH') {
          if (rejectChange) {
            const status = rejectChange
            rejectChange = 0
            if (status === 409) { token = null; version++ }
            return route.fulfill({ status, json: { error: 'Sharing failed' } })
          }
          const body = req.postDataJSON()
          expect(body.revision).toBe(String(version))
          version++
          token = body.operation === 'revoke' ? null : String(version).repeat(43)
        }
        return route.fulfill({ json: { revision: String(version), eligible: true, token, stats: {
          total: 3, anonymous: 1, former: 0, students: [{ id: 31, name: 'Demo Learner', plays: 2 }],
        } } })
      }
      if (path.endsWith('/public_recording/resolve')) {
        expect(req.headers().authorization).toBeUndefined()
        if (req.postDataJSON().token !== token) return route.fulfill({ status: 404, json: {} })
        resolves++
        if (upload) return route.fulfill({ json: { media: `${baseURL}/synthetic.webm?v=${resolves}` } })
        return route.fulfill({ json: { youtube: 'abcdefghijk' } })
      }
      return route.fulfill({ status: 404, json: { error: 'No fixture' } })
    })
    await page.goto('/admin/recordings/7')
    const toggle = page.getByRole('switch', { name: 'Share with a link' })
    await expect(toggle).toHaveAttribute('aria-checked', 'false', { timeout: 15000 })
    await expect(page.getByText('3 web plays')).toBeVisible()
    await expect(page.getByRole('link', { name: 'Demo Learner' }))
      .toHaveAttribute('href', /^\/admin\/cohorts\/11\/students\/31\/learning(?:\?|$)/)
    await toggle.click()
    await page.getByRole('button', { name: 'Cancel' }).click()
    expect(token).toBeNull()
    await toggle.click()
    await page.getByRole('button', { name: /I have permission/ }).click()
    await expect(toggle).toHaveAttribute('aria-checked', 'true')
    const old = token
    await expect(page.getByRole('button', { name: 'Copy guest link' })).toBeVisible()
    await expect(page.locator('[data-state="closing"]')).toHaveCount(0)
    await page.locator('#sharing').evaluate(el => el.scrollIntoView({ block: 'center' }))
    expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBe(0)
    await page.screenshot({ path: info.outputPath(`staff-${width}.png`) })
    await page.getByRole('button', { name: 'Copy guest link' }).click()
    await expect(page.getByRole('status').filter({ hasText: /Guest link copied|Select the link/ })).toBeVisible()
    rejectChange = 422
    await toggle.click()
    await expect(page.getByText('Sharing failed')).toBeVisible()
    await expect(toggle).toHaveAttribute('aria-checked', 'true')
    await expect(page.getByText('3 web plays')).toBeVisible()
    await page.getByRole('button', { name: 'Replace link' }).click()
    await page.getByRole('dialog').getByRole('button', { name: 'Replace link' }).click()
    await expect.poll(() => token).not.toBe(old)
    const fresh = token
    rejectChange = 409
    await toggle.click()
    await expect(toggle).toHaveAttribute('aria-checked', 'false')
    await expect(page.getByText('Sharing changed. Showing the latest settings.')).toBeVisible()
    expect(token).toBeNull()
    await toggle.click()
    await page.getByRole('button', { name: /I have permission/ }).click()
    await expect(toggle).toHaveAttribute('aria-checked', 'true')
    await page.goto('about:blank')
    guest = true
    await page.goto('/watch#' + fresh)
    await expect(page.getByRole('alert')).toContainText('unavailable')
    await page.goto('/watch#' + token)
    await expect(page.getByRole('button', { name: 'Load YouTube player' })).toBeVisible()
    await expect(page.locator('meta[name=robots]')).toHaveAttribute('content', /noindex/)
    expect(await page.locator('body').innerText()).not.toMatch(/Private|Demo|Sign in/)
    expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBe(0)
    expect(leaked).toEqual([])
    await page.screenshot({ path: info.outputPath(`guest-${width}.png`) })
    if (process.env.RECORDING_MOCK_VIDEO) {
      upload = true
      await page.reload()
      const player = page.locator('video')
      await expect(player).toBeVisible()
      expect(reports).toBe(0)
      await player.evaluate(video => video.play())
      await expect.poll(() => reports, { timeout: 9500 }).toBe(1)
      const playingSrc = await player.getAttribute('src')
      await page.evaluate(() => {
        const now = Date.now()
        Date.now = () => now + 300000
      })
      await expect.poll(() => resolves).toBe(3)
      expect(await player.getAttribute('src')).toBe(playingSrc)
      await player.evaluate(video => video.pause())
      await player.evaluate(video => { void video.play().catch(() => {}) })
      await expect.poll(() => player.getAttribute('src')).not.toBe(playingSrc)
      await expect.poll(() => player.evaluate(video => !video.paused && video.currentTime >= 5)).toBe(true)
      expect(reports).toBe(1)
      await player.evaluate(video => video.pause())
      await player.evaluate(video => {
        video.src = '/expired.webm'
        void video.play().catch(() => {})
      })
      await expect.poll(() => resolves).toBe(4)
      await expect.poll(() => player.evaluate(video => !video.paused && video.currentTime > 0)).toBe(true)
      expect(reports).toBe(1)
      expect(leaked).toEqual([])
    }
  })
}
