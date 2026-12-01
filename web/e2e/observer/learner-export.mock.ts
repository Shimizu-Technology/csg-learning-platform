import { setTimeout } from 'node:timers/promises'
import { test, expect } from '@playwright/test'

const learner = { id: 56, first_name: 'Demo', full_name: 'Demo Learner', role: 'student', is_staff: false }
const enrollment = { id: 32, cohort_id: 11, cohort_name: 'Demo Cohort', curriculum_name: 'Web Foundations', status: 'completed', can_open: false }
const archive = 'http://127.0.0.1:4198/my-work.zip'

for (const width of [390, 1280]) {
  test(`Save ZIP downloads the freshly signed archive at ${width}px`, async ({ page, baseURL }) => {
    await page.setViewportSize({ width, height: 844 })
    let statusRequests = 0
    const downloads: string[] = []

    await page.route('**/*', async route => {
      const url = new URL(route.request().url())
      if (`${url.origin}${url.pathname}` === archive) {
        downloads.push(url.search)
        return route.continue()
      }
      if (url.origin !== baseURL) return route.abort()
      switch (url.pathname) {
        case '/api/v1/sessions':
          return route.fulfill({ json: { user: learner, enrollments: [] } })
        case '/api/v1/profile':
          return route.fulfill({ json: { user: learner, enrollments: [enrollment] } })
        case '/api/v1/learner_work_export': {
          const signature = ++statusRequests === 1 ? 'initial' : 'fresh'
          await setTimeout(350)
          return route.fulfill({ json: { download_url: `${archive}?signature=${signature}`, pending: false } })
        }
        default:
          return url.pathname.startsWith('/api/') ? route.fulfill({ status: 404, json: { error: 'Not found' } }) : route.continue()
      }
    })

    await page.goto('/profile')
    await page.getByRole('button', { name: 'Download my work' }).click()
    const save = page.getByRole('button', { name: 'Save ZIP' })
    await expect(save).toBeVisible()
    expect(downloads).toEqual([])

    const [download] = await Promise.all([page.waitForEvent('download', { timeout: 8_000 }), save.click()])
    expect(download.suggestedFilename()).toBe('my-work.zip')
    expect(await download.failure()).toBeNull()
    expect(download.url()).toBe(`${archive}?signature=fresh`)
    expect(downloads).toEqual(['?signature=fresh'])
    expect(statusRequests).toBe(2)
  })
}
