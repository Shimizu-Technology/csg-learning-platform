// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter, Routes, Route } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { CourseCatalog } from './CourseCatalog'
const state = vi.hoisted(() => ({ api: { acceptCommunityPolicy: vi.fn(), getCourseOffering: vi.fn(), getCourseOfferings: vi.fn(), getPendingCoursePurchases: vi.fn(), getCourseCheckoutStatus: vi.fn(), startCourseCheckout: vi.fn() }, auth: { isSignedIn: false, user: null as unknown, enrollments: [] as unknown[], syncSession: vi.fn() } }))
vi.mock('../lib/api', () => ({ api: state.api }))
vi.mock('../contexts/AuthContext', () => ({ useAuthContext: () => state.auth }))
let host: HTMLDivElement, root: ReturnType<typeof createRoot>
afterEach(() => { act(() => root.unmount()); host.remove(); vi.clearAllMocks(); state.auth.isSignedIn = false; state.auth.user = null; state.auth.enrollments = [] })
const course = { id: 13, slug: 'course-counter', name: 'Build a counter', description: 'Learn programming', outcomes: 'Explain your code', prerequisites: 'A browser', duration: '4 hours', preview: 'Try a counter', lesson_count: 2, syllabus: [{ title: 'Section', lessons: ['First steps', 'A project'] }], checkout_available: true, price_cents: 14900, access_months: 12, instructor_message_weeks: 6, instructor_response_target: 'usually reviewed within 2 days' }
beforeEach(() => state.api.getCourseOfferings.mockResolvedValue({ data: { public_catalog_mode: 'automatic', offerings: [course] } }))
async function render(search = '') {
  host = document.createElement('div'); document.body.append(host); root = createRoot(host)
  await act(async () => root.render(<MemoryRouter initialEntries={[`/courses/course-counter${search}`]}><Routes><Route path="/courses/:slug" element={<CourseCatalog />} /></Routes></MemoryRouter>))
}
it.each(['', '?utm_source=school&checkout=canceled'])('keeps the slug-selected course and query on the header Sign in link (%s)', async search => {
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: course } })
  await render(search)
  const href = host.querySelector('header a[href^="/sign-in"]')!.getAttribute('href')!
  const params = new URLSearchParams(href.split('?')[1])
  expect(params.get('offering_id')).toBe('13')
  expect(params.get('offering_slug')).toBe('course-counter')
  if (search) { expect(params.get('utm_source')).toBe('school'); expect(params.get('checkout')).toBe('canceled') }
})

it('preserves validated offering_slug on the header Sign in link before the offering finishes loading', async () => {
  state.api.getCourseOffering.mockReturnValue(new Promise(() => undefined))
  await render()
  const href = host.querySelector('header a[href^="/sign-in"]')!.getAttribute('href')!
  const params = new URLSearchParams(href.split('?')[1])
  expect(params.get('offering_slug')).toBe('course-counter')
})
it('shows public marketing, derived syllabus and a course-specific signup intent', async () => {
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: course } })
  await render()
  expect(state.api.getCourseOffering).toHaveBeenCalledWith('course-counter')
  expect(host.querySelector('h1')?.textContent).toBe('Build a counter')
  for (const text of ['Explain your code', 'A browser', '4 hours', 'Try a counter', '2 lessons', 'First steps', 'A project']) expect(host.textContent).toContain(text)
  expect(host.querySelector('a[href="/sign-up?offering_id=13&offering_slug=course-counter"]')).not.toBeNull()
  expect(host.querySelector('main a[href="/sign-in?offering_id=13&offering_slug=course-counter"]')?.textContent).toContain('Sign in')
  expect(host.textContent).toContain('Already have an account?')
  expect(host.querySelector('a[href="/courses"]')?.textContent).toBe('Back to courses')
})
it('makes an unlisted slug recoverable without an enrollment action', async () => {
  state.api.getCourseOffering.mockResolvedValue({ error: 'Not found', status: 404, data: null })
  await render()
  expect(host.querySelector('h1')?.textContent).toBe('This course isn’t available')
  expect(host.querySelector('a[href="/courses"]')?.textContent).toBe('Browse courses')
  expect(host.querySelector('main button')).toBeNull()
  expect(document.title).toContain('Course unavailable')
  expect(host.querySelector('a[href*="offering_id"]')).toBeNull()
})
it('sends a signed-in buyer to their learning, not to sign in, when sales have closed', async () => {
  state.auth.isSignedIn = true; state.auth.user = { id: 1 }
  state.api.getCourseOffering.mockResolvedValue({ error: 'Not found', status: 404, data: null })
  state.api.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [] } })
  await render()
  expect(host.querySelector('h1')?.textContent).toBe('This course isn’t available')
  expect(host.querySelector('main a[href="/dashboard"]')?.textContent).toBe('My learning')
  expect(host.textContent).not.toMatch(/sign in/i)
})
it('opens an enrolled course on Today and promises self-paced instructor review', async () => {
  state.auth.isSignedIn = true; state.auth.user = { id: 1 }; state.auth.enrollments = [{ cohort: { id: 13 }, status: 'active' }]
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: course } }); state.api.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [] } })
  await render()
  expect(host.querySelector('a[href="/dashboard?cohort_id=13"]')?.textContent).toContain('Open course')
  expect(host.textContent).toContain('Your instructor will review your work')
  expect(host.textContent).not.toContain('individual project review come with live programs')
})

it('uses Sign in to recover an unlisted course when the school hides its catalog', async () => {
  state.api.getCourseOfferings.mockResolvedValue({ data: { public_catalog_mode: 'hidden', offerings: [course] } })
  state.api.getCourseOffering.mockResolvedValue({ error: 'Not found', status: 404, data: null })
  await render()
  expect(host.querySelector('a[href="/sign-in"]')?.textContent).toBe('Sign in')
  expect(host.querySelector('a[href="/courses"]')).toBeNull()
  expect(host.textContent).not.toContain('Try again')
})

it('shows seats remaining and guided terms on a capped small-class course page', async () => {
  const guided = {
    ...course,
    course_delivery: 'guided' as const,
    unlisted: true,
    start_date: '2026-12-01',
    access_months: 12,
    instructor_message_weeks: 8,
    guided_access_ends_on: null,
    guided_support_ends_on: null,
    seat_limit: 15,
    seats_taken: 11,
    seats_remaining: 4,
    sold_out: false,
  }
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: guided } })
  await render()
  expect(host.textContent).toContain('Small-class course')
  expect(host.textContent).toContain('Starts Dec 1, 2026')
  expect(host.textContent).toContain('4 of 15 seats remaining')
  expect(host.textContent).toContain('12 months of lesson access from your start')
  expect(host.textContent).toContain('Ask an instructor for help for 8 weeks from your start')
  expect(host.querySelector('a[href="/sign-up?offering_id=13&offering_slug=course-counter"]')).not.toBeNull()
  expect(host.querySelector('a[href="/courses"]')).toBeNull()
})

it('shows a disabled Class full state with support waitlist guidance when sold out', async () => {
  state.auth.isSignedIn = true
  state.auth.user = { id: 1 }
  state.api.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [] } })
  const full = {
    ...course,
    course_delivery: 'guided' as const,
    seat_limit: 10,
    seats_taken: 10,
    seats_remaining: 0,
    sold_out: true,
  }
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: full } })
  await render()
  expect(host.textContent).toContain('Class full · 0 of 10 seats remaining')
  const btn = [...host.querySelectorAll('main button')].find(el => el.textContent?.includes('Class full')) as HTMLButtonElement
  expect(btn).toBeDefined()
  expect(btn.disabled).toBe(true)
  expect(host.querySelector('a[href^="mailto:"]')?.textContent).toBeTruthy()
  expect(host.textContent).not.toContain('Continue to secure checkout')
})

it('sets robots noindex, nofollow meta tag for unlisted courses and cleans it up on unmount', async () => {
  const unlisted = { ...course, course_delivery: 'guided' as const, unlisted: true }
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: unlisted } })
  await render()
  const meta = document.head.querySelector('meta[name="robots"]')
  expect(meta?.getAttribute('content')).toBe('noindex, nofollow')

  await act(async () => root.unmount())
  expect(document.head.querySelector('meta[name="robots"]')).toBeNull()

  state.api.getCourseOffering.mockResolvedValue({ data: { offering: { ...course, unlisted: false } } })
  await render()
  expect(document.head.querySelector('meta[name="robots"]')).toBeNull()
})

it('renders checkout confirmation on Stripe return even when the offering is closed (404) and preserves slug for sign-in', async () => {
  state.api.getCourseOffering.mockResolvedValue({ error: 'Not found', status: 404, data: null })
  await render('?checkout=return&purchase_id=20&offering_id=13')
  expect(host.textContent).not.toContain('This course isn’t available')
  expect(host.textContent).toContain('Sign in to confirm your enrollment')
  expect(host.textContent).not.toContain('Confirming your enrollment')
  const statusSignIn = host.querySelector('main a[href^="/sign-in"]')!
  expect(statusSignIn.getAttribute('href')).toBe('/sign-in?checkout=return&purchase_id=20&offering_id=13&offering_slug=course-counter')
  const headerSignIn = host.querySelector('header a[href^="/sign-in"]')!
  expect(headerSignIn.getAttribute('href')).toContain('offering_slug=course-counter')
  expect(headerSignIn.getAttribute('href')).toContain('offering_id=13')

  await act(async () => root.unmount())
  host.remove()

  state.auth.isSignedIn = true
  state.auth.user = { id: 1 }
  state.api.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [] } })
  state.api.getCourseCheckoutStatus.mockResolvedValue({
    data: {
      status: 'fulfilled',
      can_resume: false,
      can_continue: false,
      purchase_id: 20,
      cohort: { id: 13, name: 'Python Pilot', slug: 'course-counter', unlisted: true },
      enrollment_id: 7,
    },
  })
  await render('?checkout=return&purchase_id=20&offering_id=13')
  expect(host.textContent).toContain('You’re in')
  expect(host.querySelector('a[href="/dashboard?cohort_id=13"]')?.textContent).toBe('Open Python Pilot')
  expect(host.textContent).not.toContain('Course listings are unavailable')
})

it('deduplicates canceled-checkout notices when inline checkout status is shown', async () => {
  state.auth.isSignedIn = true
  state.auth.user = { id: 1 }
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: course } })
  state.api.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [{ id: 20, cohort_id: 13 }] } })
  state.api.getCourseCheckoutStatus.mockResolvedValue({
    data: { status: 'pending', can_resume: false, can_continue: true, purchase_id: 20, cohort: { id: 13, name: 'Build a counter', slug: 'course-counter', unlisted: false }, enrollment_id: null },
  })
  await render('?checkout=canceled&offering_id=13')
  expect(host.textContent).toContain('Checkout wasn’t finished')
  expect(host.textContent).not.toContain('haven’t been charged')
  expect(host.querySelectorAll('main [role="status"]').length).toBe(0)
})

it('gates checkout on /courses/:slug behind community standards acceptance when not yet accepted', async () => {
  state.auth.isSignedIn = true
  state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: false } }
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: course } })
  state.api.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [] } })
  await render()
  const btn = [...host.querySelectorAll('main button')].find(el => el.textContent?.includes('Continue to secure checkout')) as HTMLButtonElement
  await act(async () => btn.click())
  expect(state.api.startCourseCheckout).not.toHaveBeenCalled()
  expect(host.textContent).toContain('Before class: our community guidelines')
})

it('renders the purchase terms step from ?checkout=terms with unticked checkboxes and returns to the course on Back to course', async () => {
  const selfPaced = {
    ...course,
    purchase_terms_required: true,
    purchase_terms_version: 'pt-slug-v1',
    purchase_terms_text: 'Placeholder terms for slug course.',
  }
  state.auth.isSignedIn = true
  state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: true } }
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: selfPaced } })
  state.api.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [] } })

  await render('?checkout=terms')
  expect(host.textContent).toContain('Review course terms')
  expect(host.textContent).toContain('Placeholder terms for slug course.')
  const boxes = [...host.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
  expect(boxes).toHaveLength(2)
  expect(boxes.every(box => !box.checked)).toBe(true)

  const backBtn = [...host.querySelectorAll('button')].find(el => el.textContent?.includes('Back to course'))!
  await act(async () => backBtn.click())
  expect(host.textContent).toContain('Build a counter')
  expect(host.textContent).toContain('Continue to enrollment')
})

it('preserves checkout=terms on sign-in and sign-up links for a signed-out visitor on the course page', async () => {
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: course } })
  await render('?checkout=terms')
  expect(host.querySelector('header a[href^="/sign-in"]')?.getAttribute('href')).toContain('checkout=terms')
  expect(host.querySelector('main a[href="/sign-up?offering_id=13&offering_slug=course-counter&checkout=terms"]')).not.toBeNull()
  expect(host.querySelector('main a[href="/sign-in?offering_id=13&offering_slug=course-counter&checkout=terms"]')).not.toBeNull()
})

it.each([
  [null, 'Your instructor will review your work — usually within 2 days.'],
  ['project', 'Your instructor will review your project within 3 Guam business days.'],
  ['check_card', 'One written reply to your check card within 3 Guam business days.'],
  ['none', 'No project review'],
])('shows the course review on its page (%s)', async (review_offer, line) => {
  const target = review_offer === 'none' ? null : review_offer ? 'within 3 Guam business days' : course.instructor_response_target
  state.api.getCourseOffering.mockResolvedValue({ data: { offering: { ...course, review_offer, instructor_response_target: target } } })
  await render()
  expect(host.textContent).toContain('Study on your schedule')
  expect(host.querySelector('article')?.textContent).toContain(line)
  if (review_offer) expect(host.querySelector('h1 + p')?.textContent).toContain(line)
  if (review_offer) expect(host.textContent).not.toContain('usually within 2 days')
  if (review_offer === 'none') expect(host.textContent).not.toContain('get feedback')
})
