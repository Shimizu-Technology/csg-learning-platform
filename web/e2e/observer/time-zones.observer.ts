import { expect, test, type Page } from '@playwright/test'

const chicago = 'America/Chicago'
const guam = 'Pacific/Guam'
const school = { id: 2, slug: 'actualize', name: 'Actualize', time_zone: chicago, time_zone_label: 'CT', features: { private_meetings: true } }
const slot = { id: 27, starts_at: '2027-03-16T13:00:00Z', ends_at: '2027-03-16T13:30:00Z', instructor_id: 6, instructor_name: 'Leon Shimizu', instructor_time_zone: guam, available: true }
const learner = { enrollment_id: 8, user_id: 12, full_name: 'Maya Rivera', email: 'maya@example.test', status: 'active', joined_at: '2027-03-14', module_assignments: [], time_zone: chicago }
const cohort = { id: 11, name: 'Actualize Web', curriculum_name: 'Web Foundations', start_date: '2027-03-14', status: 'active', students: [learner], modules: [], active_count: 1, announcements: [] }

async function mockActualize(page: Page, role: 'student' | 'instructor') {
  const staff = role === 'instructor'
  let preference: { time_zone: string | null; time_zone_source: 'auto' | 'manual' | null } = staff
    ? { time_zone: guam, time_zone_source: 'manual' } : { time_zone: null, time_zone_source: null }
  const changes: typeof preference[] = []
  const reservations: number[] = []
  const user = { id: staff ? 6 : 12, role, is_staff: staff, clerk_id: 'observer-fixture', first_name: staff ? 'Leon' : 'Maya', full_name: staff ? 'Leon Shimizu' : learner.full_name, email: 'fixture@example.test' }
  await page.route('**/*', async (route) => {
    const url = new URL(route.request().url())
    if (url.origin !== 'http://127.0.0.1:4189') return route.abort()
    if (!url.pathname.startsWith('/api/v1/')) return route.continue()
    switch (url.pathname) {
      case '/api/v1/sessions':
        return route.fulfill({ json: { user: { ...user, ...preference }, school, schools: [{ ...school, role }], enrollments: [] } })
      case '/api/v1/time_zone_preferences': {
        const { time_zone, time_zone_source } = route.request().postDataJSON()
        preference = { time_zone, time_zone_source }
        changes.push(preference)
        return route.fulfill({ json: preference })
      }
      case '/api/v1/profile':
        return route.fulfill({ json: { user, enrollments: [] } })
      case '/api/v1/cohorts/accessible':
        return route.fulfill({ json: { cohorts: [cohort] } })
      case '/api/v1/cohorts/11':
        return route.fulfill({ json: { cohort } })
      case '/api/v1/private_meetings': {
        if (route.request().method() === 'POST') {
          reservations.push(route.request().postDataJSON().slot_id)
          return route.fulfill({ status: 201, json: { booking: { ...slot, status: 'confirmed' } } })
        }
        return route.fulfill({ json: { cohorts: [{
          ...cohort, timezone: chicago, instructor_id: 6, instructor_name: 'Leon Shimizu', weeks: 1,
          reschedule_cutoff_hours: 24, max_student_changes: 1, bookable_week_numbers: [1], slots: [slot],
          bookings: reservations.length ? [{ ...slot, id: 31, week_number: 1, reschedule_count: 0, status: 'confirmed' }] : [],
        }] } })
      }
      default: return route.fulfill({ status: 404, json: { error: 'Fixture endpoint not found' } })
    }
  })
  return { changes, reservations }
}

for (const width of [1280, 390]) {
  test.describe(`Actualize time zones at ${width}px`, () => {
    test.use({ viewport: { width, height: 844 } })
    test.describe('Chicago device', () => {
      test.use({ timezoneId: chicago })
      test('Chicago learner saves a zone and books using both clocks', async ({ page }) => {
        await page.clock.setFixedTime(new Date('2027-03-15T10:00:00Z'))
        const { changes, reservations } = await mockActualize(page, 'student')
        await page.goto('/profile')
        const settings = page.getByRole('region', { name: 'Time zone' })
        await expect(settings.getByText('Automatic (Central Time)')).toBeVisible()
        await expect.poll(() => changes.at(-1)).toEqual({ time_zone: chicago, time_zone_source: 'auto' })

        await settings.getByRole('button', { name: 'Change' }).click()
        await settings.getByRole('searchbox').fill('guam')
        await settings.getByRole('button', { name: /Guam time/ }).click()
        await expect(settings.getByText('Your device is on Central Time. Times are shown in Guam time.')).toBeVisible()
        await settings.getByRole('button', { name: 'Dismiss' }).click()
        await page.reload()
        await expect(settings.getByText('Guam time', { exact: true })).toBeVisible()
        await expect(settings.getByText(/Your device is on/)).toHaveCount(0)

        await settings.getByRole('button', { name: 'Change' }).click()
        await settings.getByRole('button', { name: 'Use automatic' }).click()
        await expect(settings.getByText('Automatic (Central Time)')).toBeVisible()
        await expect.poll(() => changes.at(-1)).toEqual({ time_zone: chicago, time_zone_source: 'auto' })

        await page.goto('/meetings?cohort_id=11')
        const bothClocks = /Tue 8:00 AM your time · Leon's time Tue 11:00 PM ChST/
        await page.getByRole('button', { name: bothClocks }).click()
        await expect(page.getByRole('dialog').getByText(bothClocks)).toBeVisible()
        await page.getByRole('button', { name: 'Book meeting', exact: true }).click()
        await expect.poll(() => reservations).toEqual([27])
        await expect(page.getByText('Your meeting is booked.')).toBeVisible()
      })
    })

    test.describe('Guam device', () => {
      test.use({ timezoneId: guam })
      test('Leon in Guam sees the Chicago learner clock on the roster', async ({ page }) => {
        await page.clock.setFixedTime(new Date('2027-11-08T04:30:00Z'))
        const { changes } = await mockActualize(page, 'instructor')
        await page.goto('/admin/cohorts/11?tab=students')
        await expect(page.getByText("It's 10:30 PM for Maya Rivera")).toBeVisible()
        expect(changes).toHaveLength(0)
      })
    })
  })
}
