// @vitest-environment jsdom
import { renderToStaticMarkup } from 'react-dom/server'
import { MemoryRouter } from 'react-router-dom'
import { act, StrictMode } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const auth = vi.hoisted(() => ({ value: { isSignedIn: false, accessDenied: false, user: null as null | { is_staff: boolean } } }))
vi.mock('../contexts/AuthContext', () => ({ useAuthContext: () => auth.value }))

vi.mock('../lib/api', () => ({ api: { getCourseOfferings: vi.fn() } }))
import { api } from '../lib/api'
import { HomePage } from './Home'

function render() {
  return renderToStaticMarkup(<MemoryRouter><HomePage /></MemoryRouter>)
}

describe('HomePage (signed-out landing)', () => {
  beforeEach(() => {
    auth.value = { isSignedIn: false, accessDenied: false, user: null }
  })

  it('makes the invitation path obvious next to sign in', () => {
    const html = render()
    expect(html).toContain('href="/sign-in"')
    expect(html.match(/href="\/sign-up"[^>]*>[^<]*I have an invitation/g)?.length).toBeGreaterThanOrEqual(1)
    expect(html).toContain('Open your invitation email and choose “Accept invitation” to create your account')
  })

  it('keeps browsing and the school site reachable before course data loads', () => {
    const html = render()
    expect(html).toContain('href="https://codeschoolofguam.com/courses"')
    expect(html).toContain('href="https://codeschoolofguam.com/"')
    expect(html).not.toContain('Browse courses')
  })

  it('brands the landing page as Hafa Class while naming the school', () => {
    const html = render()
    expect(html).toContain('src="/hafa-class/icon-192x192.png"')
    expect(html).toMatch(/<h1 class="[^"]*font-display/)
    expect(html).toContain('bg-brand-cream')
    expect(html).toContain('aria-label="Hafa Class home"')
    expect(html).toContain('Code School of Guam')
    expect(html).not.toContain('CSG Learn')
  })

  it('explains learning without advertising an unlaunched example course', () => {
    const html = render()
    expect(html).toContain('How learning works')
    expect(html).not.toContain('Python Fundamentals')
    expect(html).not.toMatch(/Rails API|Week 4/)
  })

  it('offers staff Today', () => {
    auth.value = { isSignedIn: true, accessDenied: false, user: { is_staff: true } }
    expect(render()).toContain('Open Today')
    expect(render()).not.toContain('Continue learning')
  })

  it('offers one continue action when signed in', () => {
    auth.value = { isSignedIn: true, accessDenied: false, user: { is_staff: false } }
    const html = render()
    expect(html).toContain('Continue learning')
    expect(html).not.toContain('I have an invitation')
  })

  it('does not bounce access-denied users back toward Continue learning', () => {
    auth.value = { isSignedIn: true, accessDenied: true, user: null }
    const html = render()
    expect(html).toContain('href="/sign-in"')
    expect(html).not.toContain('Continue learning')
  })
})

describe('automatic public catalog availability', () => {
  let root: Root
  let container: HTMLDivElement
  const getOfferings = vi.mocked(api.getCourseOfferings)
  type Result = Awaited<ReturnType<typeof api.getCourseOfferings>>
  const result = (...purchasable: boolean[]): Result => ({ error: null, data: { offerings: purchasable.map((checkout_available, id) => ({
    course_delivery: 'self_paced' as const, unlisted: false, guided_access_ends_on: null, guided_support_ends_on: null, start_date: null,
    seat_limit: null, seats_taken: null, seats_remaining: null, sold_out: false,
    description: 'Public copy', image_url: null, outcomes: null, duration: null, prerequisites: null, preview: null, slug: `course-${id}`, syllabus: [], lesson_count: 0, id, name: 'Sample course', curriculum_name: 'Foundations', checkout_available,
    price_cents: 14900, currency: 'USD', access_months: 12, instructor_message_weeks: 6,
    review_offer: null, instructor_response_target: '2 Guam business days', includes_private_meetings: false,
    includes_individual_project_review: false,
    purchase_terms_required: true, purchase_terms_version: null, purchase_terms_text: null,
  })) } })
  const renderPage = async () => act(async () => root.render(<StrictMode><MemoryRouter><HomePage /></MemoryRouter></StrictMode>))
  const heroCoursesLink = () => [...container.querySelectorAll('main a[href="/courses"]')].find(a => a.textContent?.includes('Browse courses')) || null
  const footerCatalogLink = () => [...container.querySelectorAll('a[href="/courses"]')].find(a => a.textContent?.includes('See the course catalog')) || null
  const schoolLink = () => container.querySelector('a[href="https://codeschoolofguam.com/courses"]')

  beforeEach(() => {
    vi.clearAllMocks()
    auth.value = { isSignedIn: false, accessDenied: false, user: null }
    container = document.createElement('div')
    document.body.append(container)
    root = createRoot(container)
  })
  afterEach(() => { act(() => root.unmount()); container.remove() })

  it.each([[[]], [[false, false]]])('hides the catalog with no purchasable offering: %j', async (available) => {
    getOfferings.mockResolvedValue(result(...available))
    await renderPage()
    expect(heroCoursesLink()).toBeNull()
    expect(footerCatalogLink()).toBeNull()
    expect(schoolLink()).not.toBeNull()
    expect(schoolLink()?.parentElement?.children).toHaveLength(2)
  })

  it.each([false, true])('shows one catalog entry point without duplicating links (signed in: %s)', async (signedIn) => {
    auth.value = { isSignedIn: signedIn, accessDenied: false, user: signedIn ? { is_staff: false } : null }
    getOfferings.mockResolvedValue(result(false, true))
    await renderPage()
    if (signedIn) {
      expect(footerCatalogLink()?.textContent).toContain('See the course catalog')
      expect(footerCatalogLink()?.classList.contains('min-h-11')).toBe(true)
    } else {
      expect(heroCoursesLink()?.textContent).toContain('Browse courses')
      expect(footerCatalogLink()).toBeNull()
      expect(container.textContent).toContain('Browse open courses to enroll on your own')
    }
    expect(schoolLink()).not.toBeNull()
    await renderPage()
    expect(getOfferings).toHaveBeenCalledTimes(1)
  })

  it('keeps the primary Sign in CTA stable while loading and reveals Browse courses without swapping Sign in', async () => {
    let resolve!: (value: Result) => void
    getOfferings.mockReturnValue(new Promise((done) => { resolve = done }))
    await renderPage()
    const primary = container.querySelector('main a.bg-action-primary')
    expect(primary?.getAttribute('href')).toBe('/sign-in')
    expect(heroCoursesLink()).toBeNull()
    const school = schoolLink()
    expect(school).not.toBeNull()
    const heading = container.querySelector('h1')
    await act(async () => resolve(result(true)))
    expect(container.querySelector('main a.bg-action-primary')).toBe(primary)
    expect(primary?.getAttribute('href')).toBe('/sign-in')
    expect(heroCoursesLink()).not.toBeNull()
    expect(footerCatalogLink()).toBeNull()
    expect(schoolLink()).toBe(school)
    expect(container.querySelector('h1')).toBe(heading)
  })

  it.each(['response', 'rejection'])('hides the link on an API %s error', async (kind) => {
    if (kind === 'response') getOfferings.mockResolvedValue({ ...result(true), error: 'Unavailable' })
    else getOfferings.mockRejectedValue(new Error('Offline'))
    await renderPage()
    expect(heroCoursesLink()).toBeNull()
    expect(footerCatalogLink()).toBeNull()
    expect(schoolLink()).not.toBeNull()
  })

  it.each(['automatic', 'always', 'hidden'] as const)('respects %s with and without courses on sale', async mode => {
    for (const onSale of [false, true]) {
      getOfferings.mockResolvedValue({ ...result(onSale), data: { ...result(onSale).data!, public_catalog_mode: mode } })
      await act(async () => root.render(null))
      await renderPage()
      const available = mode === 'always' || (mode === 'automatic' && onSale)
      const primary = container.querySelector('main a.bg-action-primary')
      expect(primary?.getAttribute('href')).toBe('/sign-in')
      expect(Boolean(heroCoursesLink())).toBe(available)
      expect(footerCatalogLink()).toBeNull()
      expect(container.querySelectorAll('article').length).toBe(onSale && mode !== 'hidden' ? 1 : 0)
    }
  })

  it('ignores a response after unmount', async () => {
    let resolve!: (value: Result) => void
    getOfferings.mockReturnValue(new Promise((done) => { resolve = done }))
    await renderPage()
    await act(async () => root.render(null))
    await act(async () => resolve(result(true)))
    expect(container.textContent).toBe('')
  })
})

it('advertises only on-sale courses with stable links and price/format summary', async () => {
  auth.value = { isSignedIn: false, accessDenied: false, user: null }
  vi.mocked(api.getCourseOfferings).mockResolvedValue({ data: { offerings: [
    { id: 1, slug: 'course-open', name: 'Open course', course_delivery: 'self_paced', price_cents: 14900, checkout_available: true },
    { id: 2, slug: 'course-closed', name: 'Unlaunched private pilot', checkout_available: false },
  ] }, error: null } as Awaited<ReturnType<typeof api.getCourseOfferings>>)
  const container = document.createElement('div'); const root = createRoot(container)
  await act(async () => root.render(<MemoryRouter><HomePage /></MemoryRouter>))
  expect(container.querySelector('a[href="/courses/course-open"]')).not.toBeNull()
  expect(container.textContent).toContain('$149.00 USD')
  expect(container.textContent).toContain('Self-paced course')
  expect(container.textContent).not.toContain('Unlaunched private pilot')
  expect(container.textContent).not.toContain('Python Fundamentals')
  await act(async () => root.unmount())
})
