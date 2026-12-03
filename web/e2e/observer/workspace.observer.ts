import { mkdir } from 'node:fs/promises'
import { test, expect } from '@playwright/test'

const cohort = {
  id: 11, name: 'Bay Lab Cohort', curriculum_name: 'Web Foundations', active_count: 3, grade_progress_csv_available: true,
  modules: [{ id: 31, name: 'Module 1 · Foundations', lessons: [{ id: 71, title: 'First HTML Page' }] }],
}
const schools = [
  { id: 1, slug: 'csg', name: 'Bay Lab Demo School', role: 'observer' },
  { id: 2, slug: 'actualize', name: 'Orbit Demo School', role: 'instructor' },
]
const fixture = {
  '/api/v1/dashboard': { cohort_count: 1, learner_count: 3 },
  '/api/v1/cohorts': { cohorts: [cohort] },
  '/api/v1/cohorts/11': { cohort },
  '/api/v1/cohorts/11/enrollments': { enrollments: [{ id: 32, user: { id: 56, full_name: 'Demo Learner' }, status: 'active' }] },
  '/api/v1/progress/student/56': { overall: { percentage: 40 }, modules: [] },
  '/api/v1/grading_queue': { submissions: [{ id: 49, user_name: 'Demo Learner', content_block_title: 'Build a page', grade: 'A' }] },
  '/api/v1/submissions/49': { submission: { id: 49, user_name: 'Demo Learner', content_block_title: 'Build a page', grade: 'A', text: '<p>My answer.</p>', feedback: '<p>Clear structure.</p>' } },
  '/api/v1/lessons/71': { lesson: { title: 'First HTML Page', content_blocks: [
    { id: 90, body: 'Start with a heading.' },
    { id: 91, knowledge_check: { prompt: 'Which element is a heading?', options: ['h1', 'p'] } },
    { id: 92, has_s3_video: true },
  ] } },
  '/api/v1/content_blocks/92/video_stream': { stream_url: 'http://127.0.0.1:4189/mock-lesson-video' },
  '/api/v1/cohorts/11/files': { class_files: [{ id: 81, title: 'Course handout', kind: 'doc' }] },
  '/api/v1/cohorts/11/files/81/doc': { file: { title: 'Course handout' }, doc_content: 'A class handout.' },
  '/api/v1/cohorts/11/recordings': { recordings: [] },
  '/api/v1/cohorts/11/office_hours': { upcoming: [{ office_hour_id: 36, title: 'Live class', starts_at: '2026-12-02T06:00:00Z', timezone: 'Pacific/Guam' }] },
  '/api/v1/staff/private_meetings': { cohorts: [{ bookings: [] }] },
}

for (const width of [1280, 390]) {
  test(`observer role on a ${width}px viewport`, async ({ page }) => {
    await page.setViewportSize({ width, height: width > 400 ? 800 : 844 })
    const calls: string[] = []
    let failSchoolSwitch = true
    let observerSession = true
    const version = 'fixture-1'
    let acceptedAt: string | null = null
    const acknowledgement = () => ({
      version, accepted: Boolean(acceptedAt), accepted_at: acceptedAt, statements: ['Fixture student records acknowledgement.'],
    })
    await page.route('**/*', async (route) => {
      const url = new URL(route.request().url())
      if (url.origin !== 'http://127.0.0.1:4189') return route.abort()
      const path = url.pathname
      if (path === '/mock-lesson-video') return route.fulfill({ contentType: 'text/html', body: '<h1>Mock lesson video</h1>' })
      if (!path.startsWith('/api/v1/')) return route.continue()
      if (observerSession) calls.push(`${route.request().method()} ${path}`)
      if (path === '/api/v1/sessions') {
        const second = route.request().headers()['x-school-slug'] === 'actualize'
        if (second && failSchoolSwitch) {
          failSchoolSwitch = false
          return route.fulfill({ status: 503, json: { error: 'Temporarily unavailable' } })
        }
        if (second) observerSession = false
        const school = schools[second ? 1 : 0]
        return route.fulfill({ json: {
          user: { id: 51, clerk_id: 'observer-fixture', first_name: 'Demo', full_name: 'Demo Reviewer', email: 'observer@example.test', role: school.role, is_staff: second,
            ...(!second && { observer_acknowledgement: acknowledgement() }) },
          school: { ...school, brand: { source: 'school', school_id: school.id, slug: school.slug, name: school.name,
            product_name: 'Hafa Class', short_name: school.name, time_zone: 'Pacific/Guam' } },
          schools, enrollments: [],
        } })
      }
      if (path === '/api/v1/observer_acknowledgement/accept') {
        expect(route.request().postDataJSON()).toEqual({ version, accepted: true })
        acceptedAt ||= '2026-12-03T01:00:00Z'
        return route.fulfill({ json: { observer_acknowledgement: acknowledgement() } })
      }
      if (path === '/api/v1/lessons/99') return route.fulfill({ status: 403, json: { code: 'observer_read_only' } })
      if (path in fixture) return route.fulfill({ json: fixture[path as keyof typeof fixture] })
      return route.fulfill({ status: 404, json: { error: 'Not found' } })
    })
    const outputs = process.env.OBSERVER_SCREENSHOTS
    if (outputs) await mkdir(outputs, { recursive: true })
    await page.goto('/cohorts/11')
    await expect(page.getByRole('heading', { name: 'Student records access' })).toBeVisible()
    await expect(page.getByText('Fixture student records acknowledgement.')).toBeVisible()
    expect(calls).not.toContain('GET /api/v1/cohorts/11')
    const agree = page.getByRole('button', { name: 'Agree and continue' })
    await agree.focus()
    await page.keyboard.press('Enter')
    await expect(page.getByRole('heading', { name: cohort.name })).toBeVisible()
    await expect(page).toHaveURL('/cohorts/11')
    await page.reload()
    await expect(page.getByRole('heading', { name: cohort.name })).toBeVisible()
    expect(calls.filter((call) => call === 'POST /api/v1/observer_acknowledgement/accept')).toHaveLength(1)
    await page.getByRole('link', { name: schools[0].name }).click()
    await expect(page.getByRole('heading', { name: 'School overview' })).toBeVisible()
    await expect(page.getByText('1 cohort · 3 learners')).toBeVisible()
    await page.getByRole('link', { name: cohort.name }).click()
    await expect(page.getByRole('heading', { name: cohort.name })).toBeVisible()
    await expect(page.getByRole('link', { name: 'First HTML Page' })).toBeVisible()
    await expect(page.getByRole('button', { name: /add|edit|upload|save|join/i })).toHaveCount(0)
    if (outputs) await page.screenshot({ path: `${outputs}/observer-shell-${width}.png` })
    await page.getByRole('link', { name: 'Roster' }).click()
    await page.getByRole('link', { name: 'Demo Learner' }).click()
    await expect(page.getByText('40% complete')).toBeVisible()
    await page.getByRole('link', { name: 'Back to cohort overview' }).click()
    await page.getByRole('link', { name: 'Grading' }).click()
    await expect(page.getByRole('button', { name: 'Download grades CSV' })).toBeVisible()
    await page.getByRole('link', { name: 'Build a page' }).click()
    await expect(page.getByText('<p>My answer.</p>')).toBeVisible()
    await expect(page.getByText('<p>Clear structure.</p>')).toBeVisible()
    await expect(page.getByRole('textbox')).toHaveCount(0)
    await page.getByRole('link', { name: 'Back to cohort overview' }).click()
    await page.getByRole('link', { name: 'First HTML Page' }).click()
    await expect(page.getByText('Start with a heading.')).toBeVisible()
    await expect(page.getByText('Which element is a heading?')).toBeVisible()
    await expect(page.getByRole('listitem').filter({ hasText: /^h1$/ })).toBeVisible()
    await expect(page.getByRole('listitem').filter({ hasText: /^p$/ })).toBeVisible()
    await expect(page.getByRole('radio')).toHaveCount(0)
    await expect(page.getByRole('button', { name: /complete|submit/i })).toHaveCount(0)
    await page.getByRole('button', { name: 'Watch video' }).click()
    await expect(page).toHaveURL('/mock-lesson-video')
    await expect(page.getByRole('heading', { name: 'Mock lesson video' })).toBeVisible()
    await page.goBack()
    await page.getByRole('link', { name: 'Back to cohort overview' }).click()
    await page.getByRole('link', { name: 'Files' }).click()
    await page.getByRole('link', { name: 'Course handout' }).click()
    await expect(page.getByText('A class handout.')).toBeVisible()
    await expect(page.getByRole('button', { name: /upload|edit/i })).toHaveCount(0)
    await page.getByRole('link', { name: 'Back to cohort overview' }).click()
    await page.getByRole('link', { name: 'Meetings' }).click()
    await expect(page.getByText('Live class', { exact: true })).toBeVisible()
    await expect(page.getByRole('link', { name: /join/i })).toHaveCount(0)

    await page.goto('/admin/cohorts/11?tab=communication')
    await expect(page.getByRole('heading', { name: 'View only' })).toBeVisible()
    await expect(page.getByText("This page isn't available with observer access.")).toBeVisible()
    if (outputs) await page.screenshot({ path: `${outputs}/observer-view-only-${width}.png` })
    await page.goto('/admin/cohorts/11/settings')
    await expect(page.getByRole('heading', { name: 'View only' })).toBeVisible()
    await page.getByRole('link', { name: 'Back to cohort overview' }).click()
    await expect(page.getByRole('heading', { name: cohort.name })).toBeVisible()

    await page.goto('/lessons/99?cohort_id=11')
    await expect(page.getByRole('heading', { name: 'View only' })).toBeVisible()
    await page.goto('/lessons/98?cohort_id=11')
    await expect(page.getByRole('heading', { name: 'View only' })).toBeVisible()
    await expect(page.getByRole('button', { name: /try again|retry/i })).toHaveCount(0)
    expect(calls.filter((call) => /\/lessons\/(98|99)$/.test(call)).length).toBeLessThanOrEqual(2)
    expect(calls.filter((call) => call.endsWith('/settings'))).toEqual([])

    await page.getByRole('combobox', { name: 'Switch school' }).selectOption('actualize')
    await expect(page.getByRole('alert')).toHaveText(/couldn’t switch schools/i)
    await expect(page).toHaveURL(/lessons\/98/)
    await page.getByRole('button', { name: 'Try again' }).click()
    await expect(page.getByRole('combobox', { name: 'Switch school' })).toHaveCount(0)
    await expect(page.getByText("This page isn't available with observer access.")).toHaveCount(0)
    expect(calls.filter((call) => !/^(GET|HEAD) /.test(call) && call !== 'POST /api/v1/sessions')).toEqual(['POST /api/v1/observer_acknowledgement/accept'])
  })
}
