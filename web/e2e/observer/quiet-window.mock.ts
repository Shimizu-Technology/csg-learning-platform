import { expect, test } from '@playwright/test'
import type { QuietWindow } from '../../src/types/api'

const school = { id: 2, slug: 'actualize', name: 'Demo School', role: 'instructor' }
const cohort = {
  id: 11, name: 'Demo Cohort', curriculum_id: 31, curriculum_name: 'Foundations',
  status: 'active', course_delivery: 'program', students: [], modules: [], settings: {},
}

for (const width of [1280, 390]) {
  test(`instructor saves and clears a quiet window at ${width}px`, async ({ page, baseURL }) => {
    await page.setViewportSize({ width, height: width === 390 ? 844 : 800 })
    let saved: QuietWindow | null = null
    let fail = true
    await page.route('**/*', async (route) => {
      const url = new URL(route.request().url())
      if (url.origin !== baseURL) return route.abort()
      if (!url.pathname.startsWith('/api/v1/')) return route.continue()
      switch (url.pathname) {
        case '/api/v1/sessions':
          return route.fulfill({ json: {
            user: { id: 51, clerk_id: 'observer-fixture', first_name: 'Demo', full_name: 'Demo Instructor', role: 'instructor', is_staff: true },
            school: { ...school, time_zone: 'America/Chicago', time_zone_label: 'CT', brand: { source: 'school', school_id: school.id, slug: school.slug, name: school.name,
              product_name: 'Hafa Class', short_name: school.name, time_zone: 'America/Chicago', time_zone_label: 'CT' } },
            schools: [school], enrollments: [],
          } })
        case '/api/v1/cohorts/11':
          return route.fulfill({ json: { cohort } })
        case '/api/v1/cohorts':
          return route.fulfill({ json: { cohorts: [cohort] } })
        case '/api/v1/cohorts/11/home':
          return route.fulfill({ json: { home: { permissions: { can_manage_schedule: true } } } })
        case '/api/v1/cohorts/11/office_hours':
          return route.request().method() === 'POST'
            ? route.fulfill({ status: 201, json: { office_hour: { id: 1 } } })
            : route.fulfill({ json: { office_hours: [] } })
        case '/api/v1/cohorts/11/quiet_window':
          if (route.request().method() === 'PATCH') {
            if (fail) {
              fail = false
              return route.fulfill({ status: 503, json: { error: 'Could not save right now.' } })
            }
            saved = route.request().postDataJSON().quiet_window
          }
          return route.fulfill({ json: { quiet_window: saved, time_zone: 'America/Chicago',
            warning: Boolean(saved && url.searchParams.get('at') === '2027-03-12T18:00:00.000Z') } })
        default:
          return route.fulfill({ status: 404, json: { error: 'Fixture not found' } })
      }
    })

    await page.goto('/admin/cohorts/11?tab=settings')
    const enabled = page.getByRole('checkbox', { name: 'Use a quiet window' })
    const save = page.getByRole('button', { name: 'Save quiet window' })
    await expect(enabled).not.toBeChecked()
    await enabled.check()
    await expect(page.getByRole('checkbox', { name: 'Friday' })).toBeChecked()
    await expect(page.getByRole('checkbox', { name: 'End on the following day' })).toBeChecked()
    await expect(page.getByLabel('Start time')).toHaveValue('12:00')
    await page.getByLabel('End time').fill('22:30')
    await save.click()
    await expect(page.getByText('Could not save right now.')).toBeVisible()
    await expect(page.getByLabel('End time')).toHaveValue('22:30')
    await save.click()
    await expect(page.getByText('Quiet window saved.')).toBeVisible()
    expect(saved).toEqual({ days: [5], start_time: '12:00', end_time: '22:30', ends_next_day: true })
    await page.reload()
    await expect(page.getByLabel('End time')).toHaveValue('22:30')
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width)

    await page.goto('/admin/cohorts/11?tab=schedule')
    await page.getByRole('button', { name: 'Add session' }).click()
    await page.getByLabel('Title').fill('Demo office hours')
    await page.getByLabel('Starts').fill('2027-03-12T12:00')
    await page.getByLabel('Ends').fill('2027-03-12T13:00')
    await page.getByLabel('Meeting URL').fill('https://example.test/meeting')
    await expect(page.getByText('This session overlaps the quiet window.', { exact: false })).toBeVisible()
    await page.getByRole('button', { name: 'Add to schedule' }).click()
    await expect(page.getByText('Session added.')).toBeVisible()

    await page.goto('/admin/cohorts/11?tab=settings')
    await enabled.uncheck()
    await save.click()
    await expect(page.getByText('Quiet window turned off.')).toBeVisible()
    expect(saved).toBeNull()
  })
}
