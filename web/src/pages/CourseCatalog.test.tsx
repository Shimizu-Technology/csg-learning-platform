// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { Link, MemoryRouter, Route, Routes, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { CourseCatalog } from './CourseCatalog'

const state = vi.hoisted(() => ({ auth: { isSignedIn: false, isLoading: false, user: null as unknown, enrollments: [], sessionError: null as string | null, sessionErrorCode: null as string | null, sessionSignupClosed: false, schoolSlug: null as string | null, schools: undefined as { slug: string }[] | undefined, syncSession: vi.fn() }, acceptCheckoutGuidelines: vi.fn(), acceptCommunityPolicy: vi.fn(), getCourseOffering: vi.fn(), getCourseOfferings: vi.fn(), getPendingCoursePurchases: vi.fn(), getCourseCheckoutStatus: vi.fn(), startCourseCheckout: vi.fn() }))
vi.mock('../contexts/AuthContext', () => ({ useAuthContext: () => state.auth }))
vi.mock('../lib/api', () => ({ api: state }))
let root: Root, container: HTMLDivElement
const offering = { id: 13, name: 'Python', slug: 'course-python', lesson_count: 1, syllabus: [{ title: 'Section', lessons: ['Public lesson'] }], curriculum_name: 'Foundations', checkout_available: true, price_cents: 14900, access_months: 12, instructor_message_weeks: 6, instructor_response_target: '2 Guam business days' }
beforeEach(() => {
  vi.clearAllMocks()
  state.auth.sessionErrorCode = null; state.auth.sessionSignupClosed = false; state.auth.schoolSlug = null; state.auth.schools = undefined
  state.auth.isSignedIn = false; state.auth.isLoading = false; state.auth.user = null; state.auth.sessionError = null
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [offering, { ...offering, id: 14, name: 'Ruby' }] } })
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [] } })
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
})
afterEach(() => { act(() => root.unmount()); container.remove() })
const render = async (url = '/courses') => act(async () => root.render(<MemoryRouter initialEntries={[url]}><CourseCatalog /></MemoryRouter>))
it('carries the selected server-listed offering into signup and sign-in with slug preserved', async () => {
  await render('/courses?offering_id=13')
  expect(container.querySelector('a[href="/sign-up?offering_id=13&offering_slug=course-python"]')).not.toBeNull()
  expect(container.querySelector('main a[href="/sign-in?offering_id=13&offering_slug=course-python"]')?.textContent).toContain('Sign in')
  expect(container.textContent).not.toContain('Ruby')
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})
it('lets a learner leave a query-selected course and browse every offering', async () => {
  await render('/courses?offering_id=13')
  expect(container.textContent).not.toContain('Ruby')
  const allCourses = Array.from(container.querySelectorAll('a')).find(link => link.textContent === 'Back to courses')
  expect(allCourses?.getAttribute('href')).toBe('/courses')
  await act(async () => allCourses!.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, button: 0 })))
  expect(container.textContent).toContain('Python')
  expect(container.textContent).toContain('Ruby')
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})
it('validates a stale or forged course id against the server listing', async () => {
  await render('/courses?offering_id=999')
  expect(container.textContent).toContain('not currently listed')
  expect(container.querySelector('a[href="/sign-up?offering_id=999"]')).toBeNull()
})
it('returns a signed-in learner to the selected checkout step without starting a payment', async () => {
  state.auth.isSignedIn = true; state.auth.user = { id: 1 }
  await render('/courses?offering_id=13')
  expect(state.getPendingCoursePurchases).toHaveBeenCalledTimes(1)
  expect(container.textContent).not.toContain('Staff preview')
  expect(container.textContent).toContain('Continue to secure checkout')
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})
it.each([false, true])('shows Not open yet without identifying a test student (signed in %s)', async signedIn => {
  state.auth.isSignedIn = signedIn
  state.auth.user = signedIn ? { id: 1 } : null
  state.getCourseOffering.mockResolvedValue({ data: { offering: { ...offering, checkout_available: false } } })
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [{ id: 20, cohort_id: 13, checkout_closed: true }] } })
  await act(async () => root.render(<MemoryRouter initialEntries={['/courses/course-python']}><Routes><Route path="/courses/:slug" element={<CourseCatalog />} /></Routes></MemoryRouter>))
  expect(container.textContent).toContain('Python')
  expect(container.textContent).toContain('Not open yet')
  expect(container.textContent).not.toMatch(/test student|continue checkout|secure checkout/i)
  // Someone who already paid can still reach their confirmation after sales close.
  const paid = [...container.querySelectorAll('a')].find(link => link.textContent === 'Already paid? Check your enrollment')
  expect(Boolean(paid)).toBe(signedIn)
  if (signedIn) expect(paid!.getAttribute('href')).toContain('checkout=return&purchase_id=20')
})

it('keeps the guided wording when enrollment is closed', async () => {
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [{ ...offering, course_delivery: 'guided', checkout_available: false }] } })
  await render('/courses?offering_id=13')
  expect(container.textContent).toContain('Enrollment is not open yet')
})

it('offers checkout to the signed-in student with access to a restricted course', async () => {
  state.auth.isSignedIn = true
  state.auth.user = { id: 1 }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [{ ...offering, checkout_available: false }] } })
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [], available_cohort_ids: [13] } })
  await render('/courses?offering_id=13')
  expect(container.textContent).toContain('Continue to secure checkout')
})

it('blocks another payment while a purchase is pending', async () => {
  state.auth.isSignedIn = true; state.auth.user = { id: 1 }
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [{ id: 20, cohort_id: 13 }] } })
  await render('/courses?offering_id=13')
  expect(container.textContent).toContain('Check enrollment confirmation')
  expect(container.textContent).not.toContain('Continue to secure checkout')
})
it('fails closed when purchase status cannot be checked', async () => {
  state.auth.isSignedIn = true; state.auth.user = { id: 1 }
  state.getPendingCoursePurchases.mockResolvedValue({ data: null, error: 'Offline' })
  await render('/courses?offering_id=13')
  expect(container.textContent).toContain('couldn’t check your purchases')
  expect(container.textContent).not.toContain('Continue to secure checkout')
})
it('keeps canceled checkout at the selected course with honest recovery copy', async () => {
  await render('/courses?checkout=canceled&offering_id=13')
  expect(container.textContent).toContain('Checkout wasn’t completed')
  expect(container.textContent).not.toContain('haven’t been charged')
  expect(container.textContent).not.toContain('Ruby')
})

it('shows the community standards gate before starting checkout when terms are unaccepted', async () => {
  state.auth.isSignedIn = true
  state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: false } }
  state.auth.syncSession.mockResolvedValue(true)
  state.acceptCommunityPolicy.mockResolvedValue({ data: { accepted: true } })
  state.startCourseCheckout.mockResolvedValue({ data: null, error: 'Checkout unavailable' })
  await render('/courses?offering_id=13')

  const checkoutBtn = [...container.querySelectorAll('button')].find(el => el.textContent?.includes('Continue to secure checkout'))!
  await act(async () => checkoutBtn.click())
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
  expect(container.textContent).toContain('Before class: our community guidelines')

  const checkbox = container.querySelector('input[type="checkbox"]') as HTMLInputElement
  await act(async () => checkbox.click())
  const agreeBtn = [...container.querySelectorAll('button')].find(el => el.textContent === 'Agree and continue')!
  await act(async () => agreeBtn.click())
  expect(state.acceptCommunityPolicy).toHaveBeenCalledWith('2026-08-17')
  expect(state.auth.syncSession).toHaveBeenCalledOnce()
  expect(state.startCourseCheckout).toHaveBeenCalledWith(13)
})

it('shows continue checkout on signed-in cancel with an owned pending purchase', async () => {
  state.auth.isSignedIn = true; state.auth.user = { id: 1 }
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [{ id: 20, cohort_id: 13 }] } })
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { status: 'pending', can_continue: true, cohort: { id: 13, name: 'Python' } } })
  await render('/courses?checkout=canceled&offering_id=13')
  expect(container.textContent).toContain('Checkout wasn’t finished')
  expect([...container.querySelectorAll('button')].some(el => el.textContent === 'Continue checkout')).toBe(true)
  expect(container.textContent).not.toContain('Confirming your enrollment')
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})

it('keeps the catalog reachable with an empty state linking to the school interest form', async () => {
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [] } })
  await render()
  expect(container.textContent).toContain('Courses are being prepared')
  expect(container.querySelector('a[href="https://codeschoolofguam.com/courses"]')?.textContent).toContain('Explore courses')
})

it.each(['admin', 'instructor'])('shows %s a staff preview without requesting student purchases', async (role) => {
  state.auth.isSignedIn = true; state.auth.user = { id: 1, role, is_staff: true }
  state.getPendingCoursePurchases.mockResolvedValue({ data: null, error: 'Forbidden' })
  await render()
  expect(state.getPendingCoursePurchases).not.toHaveBeenCalled()
  const cards = [...container.querySelectorAll('article')]
  expect(cards).toHaveLength(2)
  for (const card of cards) {
    expect(card.textContent).toContain('Staff preview — students see the enrollment button here.')
    expect(card.textContent).toContain('$149.00')
    expect(card.textContent).toContain('12 months of lesson access')
    expect(card.textContent).not.toContain('could not check your purchases')
    expect(card.textContent).not.toContain('Checking your purchases')
    expect(card.querySelector('button')).toBeNull()
    expect(card.querySelector('a')?.textContent).toBe('View course')
  }
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})

it.each([true, false])('waits for the user role before checking purchases (staff: %s)', async (isStaff) => {
  state.auth.isSignedIn = true
  await render()
  expect(state.getPendingCoursePurchases).not.toHaveBeenCalled()
  state.auth.user = { id: 1, is_staff: isStaff }
  await render()
  expect(state.getPendingCoursePurchases).toHaveBeenCalledTimes(isStaff ? 0 : 1)
  expect(container.textContent).toContain(isStaff ? 'Staff preview' : 'Continue to secure checkout')
})

it('shows public description and image without the internal curriculum label', async () => {
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [{ ...offering, description: 'Build a synthetic project', image_url: 'https://example.test/course.png', curriculum_name: 'Internal draft label' }] } })
  await render()
  expect(container.textContent).toContain('Build a synthetic project')
  expect(container.textContent).not.toContain('Internal draft label')
  expect(container.querySelector('article img')?.getAttribute('src')).toBe('https://example.test/course.png')
})

it('walks a buyer through Community Guidelines then unticked purchase terms and handles terms version updates', async () => {
  const selfPacedOffering = {
    ...offering,
    review_offer: 'none',
    purchase_terms_required: true,
    purchase_terms_version: 'pt-version1',
    purchase_terms_text: 'Placeholder terms v1: refund rule and access period.',
  }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [selfPacedOffering] } })
  state.auth.isSignedIn = true
  state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: false } }
  state.acceptCommunityPolicy.mockResolvedValue({ data: { community_policy: { version: '2026-08-17', accepted: true } } })
  state.auth.syncSession.mockImplementation(async () => {
    state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: true } }
    return true
  })
  state.startCourseCheckout
    .mockResolvedValueOnce({
      data: null,
      error: 'The course terms changed. Review the updated terms and confirm both boxes to continue.',
      errorCode: 'purchase_terms_required',
      errorPurchaseTerms: { version: 'pt-version2', text: 'Placeholder terms v2: updated refund rule.' },
    })
    .mockResolvedValueOnce({ data: null, error: 'Temporarily unavailable' })

  await render('/courses?offering_id=13')
  const enrollBtn = [...container.querySelectorAll('button')].find(el => el.textContent?.includes('Continue to enrollment'))!
  expect(enrollBtn).toBeDefined()
  await act(async () => enrollBtn.click())

  // Step 1: Community Guidelines first.
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
  expect(container.textContent).toContain('Before class: our community guidelines')
  const guidelinesBox = container.querySelector('input[type="checkbox"]') as HTMLInputElement
  expect(guidelinesBox.checked).toBe(false)
  await act(async () => guidelinesBox.click())
  const agreeBtn = [...container.querySelectorAll('button')].find(el => el.textContent === 'Agree and continue')!
  await act(async () => agreeBtn.click())
  await render('/courses?offering_id=13&checkout=terms')

  // Step 2: Purchase terms with two unticked boxes.
  expect(container.textContent).toContain('Review course terms')
  expect(container.textContent).toContain('No project review')
  expect(container.textContent).toContain('Placeholder terms v1: refund rule and access period.')
  const checkboxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
  expect(checkboxes).toHaveLength(2)
  expect(checkboxes[0].checked).toBe(false)
  expect(checkboxes[1].checked).toBe(false)
  const continueBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find(el => el.textContent?.includes('Continue to secure checkout'))!
  expect(continueBtn.disabled).toBe(true)

  // Checking only the 18+ box keeps Continue disabled.
  await act(async () => checkboxes[1].click())
  expect(checkboxes[0].checked).toBe(false)
  expect(checkboxes[1].checked).toBe(true)
  expect(continueBtn.disabled).toBe(true)
  await act(async () => checkboxes[1].click())

  // Checking only the terms box keeps Continue disabled.
  await act(async () => checkboxes[0].click())
  expect(continueBtn.disabled).toBe(true)
  await act(async () => checkboxes[1].click())
  expect(continueBtn.disabled).toBe(false)

  // Submitting sends v1; server says terms changed -> updates text and resets both boxes to unticked.
  await act(async () => continueBtn.click())
  expect(state.startCourseCheckout).toHaveBeenCalledWith(13, { purchaseTermsVersion: 'pt-version1', confirmedAdult: true })
  expect(container.textContent).toContain('Placeholder terms v2: updated refund rule.')
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('The course terms changed')
  const refreshedBoxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
  expect(refreshedBoxes[0].checked).toBe(false)
  expect(refreshedBoxes[1].checked).toBe(false)
  expect(continueBtn.disabled).toBe(true)

  // Re-ticking both submits v2.
  await act(async () => refreshedBoxes[0].click())
  await act(async () => refreshedBoxes[1].click())
  await act(async () => continueBtn.click())
  expect(state.startCourseCheckout).toHaveBeenLastCalledWith(13, { purchaseTermsVersion: 'pt-version2', confirmedAdult: true })
})

it('shows the load error screen when session loading fails on ?checkout=terms, retries via syncSession, and supports Back to course', async () => {
  const selfPacedOffering = {
    ...offering,
    purchase_terms_required: true,
    purchase_terms_version: 'pt-version1',
    purchase_terms_text: 'Placeholder terms v1.',
  }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [selfPacedOffering] } })
  state.auth.isSignedIn = true
  state.auth.isLoading = true
  state.auth.user = null
  state.auth.sessionError = null

  // While session is loading, shows loading message.
  await render('/courses?offering_id=13&checkout=terms')
  expect(container.textContent).toContain('Loading course terms…')

  // Session finishes without a user -> error layout with Try again and Back to course.
  state.auth.isLoading = false
  state.auth.sessionError = 'Could not connect to your CSG account.'
  await render('/courses?offering_id=13&checkout=terms')
  expect(container.textContent).not.toContain('Loading course terms…')
  expect(container.textContent).toContain("We couldn't load course terms")
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('Could not connect to your CSG account.')

  // Retry succeeds via syncSession() -> terms appear.
  state.auth.syncSession.mockImplementation(async () => {
    state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: true } }
    state.auth.sessionError = null
    return true
  })
  const tryAgainBtn = [...container.querySelectorAll('button')].find(el => el.textContent === 'Try again')!
  await act(async () => tryAgainBtn.click())
  expect(state.auth.syncSession).toHaveBeenCalledOnce()
  await render('/courses?offering_id=13&checkout=terms')
  expect(container.textContent).toContain('Review course terms')
  expect(container.textContent).toContain('Placeholder terms v1.')

  // Back to course exits the terms step when session failed.
  state.auth.user = null
  state.auth.isLoading = false
  state.auth.sessionError = 'Temporary outage.'
  await render('/courses?offering_id=13&checkout=terms')
  const backBtn = [...container.querySelectorAll('button')].find(el => el.textContent === 'Back to course')!
  await act(async () => backBtn.click())
  expect(container.textContent).not.toContain("We couldn't load course terms")
  expect(container.textContent).toContain('Python')
})

it('leaves the terms step on 409 checkout_already_open, reloads pending purchases, and lets the normal resume button continue without acceptance', async () => {
  const selfPacedOffering = {
    ...offering,
    purchase_terms_required: true,
    purchase_terms_version: 'pt-version2',
    purchase_terms_text: 'Placeholder terms v2.',
  }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [selfPacedOffering] } })
  state.auth.isSignedIn = true
  state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: true } }
  state.getPendingCoursePurchases
    .mockResolvedValueOnce({ data: { purchases: [] } })
    .mockResolvedValueOnce({ data: { purchases: [{ id: 20, cohort_id: 13 }] } })
  state.getCourseCheckoutStatus.mockResolvedValue({
    data: { status: 'pending', can_continue: true, can_resume: false, purchase_id: 20, cohort: { id: 13, name: 'Python', slug: 'course-python', unlisted: false }, enrollment_id: null },
  })
  state.startCourseCheckout
    .mockResolvedValueOnce({
      data: null,
      status: 409,
      errorCode: 'checkout_already_open',
      error: 'You already have a checkout open. It uses the terms you agreed to when you started it.',
    })
    .mockResolvedValueOnce({ data: null, error: 'Stubbed redirect check' })

  await render('/courses?offering_id=13&checkout=terms')
  const checkboxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
  await act(async () => checkboxes[0].click())
  await act(async () => checkboxes[1].click())
  const continueBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find(el => el.textContent?.includes('Continue to secure checkout'))!
  await act(async () => continueBtn.click())

  expect(container.textContent).not.toContain('Review course terms')
  expect(state.getPendingCoursePurchases).toHaveBeenCalledTimes(2)
  expect(container.textContent).toContain('You already have a checkout open. It uses the terms you agreed to when you started it.')
  const resumeBtn = [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!
  expect(resumeBtn).toBeDefined()
  await act(async () => resumeBtn.click())
  expect(state.startCourseCheckout).toHaveBeenLastCalledWith(13)
})

it('preserves checkout=terms on catalog auth links only when a valid offering is selected', async () => {
  await render('/courses?offering_id=13&checkout=terms')
  expect(container.querySelector('header a[href="/sign-in?offering_id=13&checkout=terms"]')).not.toBeNull()
  expect(container.querySelector('main a[href="/sign-up?offering_id=13&offering_slug=course-python&checkout=terms"]')).not.toBeNull()
  expect(container.querySelector('main a[href="/sign-in?offering_id=13&offering_slug=course-python&checkout=terms"]')).not.toBeNull()

  await act(async () => root.unmount())
  root = createRoot(container)
  await render('/courses?checkout=terms')
  expect(container.querySelector('header a[href="/sign-in"]')).not.toBeNull()
  expect(container.querySelector('main a[href*="checkout=terms"]')).toBeNull()
})

it('focuses and scrolls the terms heading on open and version change without stealing focus on unrelated errors', async () => {
  const scrollIntoView = vi.fn()
  Element.prototype.scrollIntoView = scrollIntoView
  const selfPacedOffering = {
    ...offering,
    purchase_terms_required: true,
    purchase_terms_version: 'pt-v1',
    purchase_terms_text: 'Terms v1.',
  }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [selfPacedOffering] } })
  state.auth.isSignedIn = true
  state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: true } }
  state.startCourseCheckout
    .mockResolvedValueOnce({ data: null, error: 'Network hiccup' })
    .mockResolvedValueOnce({
      data: null,
      error: 'The course terms changed.',
      errorCode: 'purchase_terms_required',
      errorPurchaseTerms: { version: 'pt-v2', text: 'Terms v2.' },
    })

  await render('/courses?offering_id=13&checkout=terms')
  const heading = container.querySelector<HTMLHeadingElement>('#purchase-terms-title')!
  expect(heading.tabIndex).toBe(-1)
  expect(document.activeElement).toBe(heading)
  expect(scrollIntoView).toHaveBeenCalledTimes(1)
  expect(scrollIntoView).toHaveBeenLastCalledWith({ block: 'start', behavior: 'auto' })

  const checkboxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
  await act(async () => checkboxes[0].click())
  await act(async () => checkboxes[1].click())
  const continueBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find(el => el.textContent?.includes('Continue to secure checkout'))!
  await act(async () => continueBtn.focus())
  expect(document.activeElement).toBe(continueBtn)

  // Unrelated error: does not steal focus or scroll again.
  await act(async () => continueBtn.click())
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('Network hiccup')
  expect(document.activeElement).toBe(continueBtn)
  expect(scrollIntoView).toHaveBeenCalledTimes(1)

  // Replacement version arrives: moves focus back to heading and scrolls with behavior: auto.
  await act(async () => continueBtn.click())
  expect(document.activeElement).toBe(heading)
  expect(scrollIntoView).toHaveBeenCalledTimes(2)
  expect(scrollIntoView).toHaveBeenLastCalledWith({ block: 'start', behavior: 'auto' })
})

it('ignores a late resume answer for one purchase after the buyer opens another', async () => {
  state.auth.isSignedIn = true; state.auth.user = { id: 1 }
  state.getCourseCheckoutStatus.mockImplementation(async (id: string) => ({
    data: { status: 'pending', can_continue: true, cohort: { id: id === '20' ? 13 : 14, name: id === '20' ? 'Python' : 'Ruby' } },
  }))
  let answer: (value: unknown) => void = () => {}
  state.startCourseCheckout.mockReturnValue(new Promise((resolve) => { answer = resolve }))
  await act(async () => root.render(
    <MemoryRouter initialEntries={['/courses?checkout=return&purchase_id=20&offering_id=13']}>
      <Link to="/courses?checkout=return&purchase_id=21&offering_id=14">Other purchase</Link>
      <CourseCatalog />
    </MemoryRouter>,
  ))
  await act(async () => [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!.click())
  expect(state.startCourseCheckout).toHaveBeenCalledWith(13)

  await act(async () => [...container.querySelectorAll('a')].find(el => el.textContent === 'Other purchase')!.click())
  await act(async () => answer({ data: null, errorCode: 'purchase_terms_required', error: 'Review the terms', errorPurchaseTerms: { version: 'python-terms', text: 'Python course terms' } }))
  expect(container.textContent).toContain('Reference #21')
  expect(container.textContent).not.toContain('Python course terms')
})

it('does not send the buyer to an earlier purchase when its resume answer arrives late', async () => {
  window.location.hash = ''
  state.auth.isSignedIn = true; state.auth.user = { id: 1 }
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { status: 'pending', can_continue: true, cohort: { id: 13, name: 'Python' } } })
  let answer: (value: unknown) => void = () => {}
  state.startCourseCheckout.mockReturnValue(new Promise((resolve) => { answer = resolve }))
  await act(async () => root.render(
    <MemoryRouter initialEntries={['/courses?checkout=return&purchase_id=20&offering_id=13']}>
      <Link to="/courses?checkout=return&purchase_id=21&offering_id=14">Other purchase</Link>
      <CourseCatalog />
    </MemoryRouter>,
  ))
  await act(async () => [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!.click())
  await act(async () => [...container.querySelectorAll('a')].find(el => el.textContent === 'Other purchase')!.click())
  // A hash URL is a redirect jsdom can follow, so the test can see it.
  await act(async () => answer({ data: { url: '#earlier-checkout' } }))
  expect(container.textContent).toContain('Reference #21')
  expect(window.location.hash).toBe('')
})

it('drops a late resume answer that went through the community guidelines first', async () => {
  window.location.hash = ''
  const policy = (accepted: boolean) => ({ id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted } })
  state.auth.isSignedIn = true; state.auth.user = policy(false)
  state.acceptCommunityPolicy.mockResolvedValue({ data: { community_policy: { version: '2026-08-17', accepted: true } } })
  state.auth.syncSession.mockImplementation(async () => { state.auth.user = policy(true); return true })
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { status: 'pending', can_continue: true, cohort: { id: 13, name: 'Python' } } })
  let answer: (value: unknown) => void = () => {}
  state.startCourseCheckout.mockReturnValue(new Promise((resolve) => { answer = resolve }))
  await act(async () => root.render(
    <MemoryRouter initialEntries={['/courses?checkout=return&purchase_id=20&offering_id=13']}>
      <Link to="/courses?checkout=return&purchase_id=21&offering_id=14">Other purchase</Link>
      <CourseCatalog />
    </MemoryRouter>,
  ))
  const button = (label: string) => [...container.querySelectorAll('button')].find(el => el.textContent?.includes(label))!
  await act(async () => button('Continue checkout').click())
  expect(container.textContent).toContain('Before class: our community guidelines')
  for (const box of container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')) await act(async () => box.click())
  await act(async () => button('Agree and continue').click())
  expect(state.startCourseCheckout).toHaveBeenCalledWith(13)

  await act(async () => [...container.querySelectorAll('a')].find(el => el.textContent === 'Other purchase')!.click())
  await act(async () => answer({ data: { url: '#earlier-checkout' } }))
  expect(container.textContent).toContain('Reference #21')
  expect(window.location.hash).toBe('')
})

it('still opens checkout after the community guidelines when the buyer stays on that purchase', async () => {
  window.location.hash = ''
  const policy = (accepted: boolean) => ({ id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted } })
  state.auth.isSignedIn = true; state.auth.user = policy(false)
  state.acceptCommunityPolicy.mockResolvedValue({ data: { community_policy: { version: '2026-08-17', accepted: true } } })
  state.auth.syncSession.mockImplementation(async () => { state.auth.user = policy(true); return true })
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { status: 'pending', can_continue: true, cohort: { id: 13, name: 'Python' } } })
  let answer: (value: unknown) => void = () => {}
  state.startCourseCheckout.mockReturnValue(new Promise((resolve) => { answer = resolve }))
  await act(async () => root.render(
    <MemoryRouter initialEntries={['/courses?checkout=return&purchase_id=20&offering_id=13']}>
      <Link to="/courses?checkout=return&purchase_id=20">Same purchase</Link>
      <CourseCatalog />
    </MemoryRouter>,
  ))
  const button = (label: string) => [...container.querySelectorAll('button')].find(el => el.textContent?.includes(label))!
  await act(async () => button('Continue checkout').click())
  for (const box of container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')) await act(async () => box.click())
  await act(async () => button('Agree and continue').click())
  await act(async () => [...container.querySelectorAll('a')].find(el => el.textContent === 'Same purchase')!.click())
  await act(async () => answer({ data: { url: '#resumed-checkout' } }))
  expect(window.location.hash).toBe('#resumed-checkout')
  window.location.hash = ''
})

it('shows the course’s current review with terms the server sends back', async () => {
  state.auth.isSignedIn = true
  state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: true } }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [{ ...offering, purchase_terms_required: true, purchase_terms_version: 'pt-old', purchase_terms_text: 'Placeholder old terms.', review_offer: 'project', instructor_response_target: 'within 5 Guam business days' }] } })
  state.startCourseCheckout.mockResolvedValueOnce({ data: null, errorCode: 'purchase_terms_required', error: 'Review the course terms.',
    errorPurchaseTerms: { version: 'pt-new', text: 'Placeholder new terms.' }, errorCourseReview: { review_offer: 'none', instructor_response_target: null } })
  await render('/courses?offering_id=13&checkout=terms')
  expect(container.textContent).toContain('Your instructor will review your project within 5 Guam business days.')
  const button = (label: string) => [...container.querySelectorAll('button')].find(el => el.textContent?.includes(label))!
  for (const box of container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')) await act(async () => box.click())
  await act(async () => button('Continue to secure checkout').click())
  expect(container.textContent).toContain('Placeholder new terms.')
  expect(container.textContent).toContain('No project review')
  expect(container.textContent).not.toContain('review your project')
})

it('shows terms the server asks for when the course changed after the page loaded', async () => {
  state.auth.isSignedIn = true
  state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: true } }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [{ ...offering, purchase_terms_required: false }] } })
  state.startCourseCheckout
    .mockResolvedValueOnce({ data: null, errorCode: 'purchase_terms_required', error: 'Review the course terms.', errorPurchaseTerms: { version: 'pt-new', text: 'Placeholder new terms.' } })
    .mockResolvedValueOnce({ data: null, error: 'Stubbed redirect check' })
  await render('/courses?offering_id=13')
  const button = (label: string) => [...container.querySelectorAll('button')].find(el => el.textContent?.includes(label))!
  await act(async () => button('Continue to secure checkout').click())
  expect(container.textContent).toContain('Placeholder new terms.')

  for (const box of container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')) await act(async () => box.click())
  await act(async () => button('Continue to secure checkout').click())
  expect(state.startCourseCheckout).toHaveBeenLastCalledWith(13, { purchaseTermsVersion: 'pt-new', confirmedAdult: true })
})

it('describes each review separately in a mixed catalog', async () => {
  const offers = [null, 'project', 'check_card', 'none']
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: offers.map((review_offer, id) => ({
    ...offering, id, review_offer, instructor_response_target: 'within 5 Guam business days',
  })) } })
  await render()
  expect(container.textContent).not.toContain('get feedback from a real instructor')
  const cards = container.querySelectorAll('article')
  expect(cards[0].textContent).toContain('Your instructor will review your work — within 5 Guam business days.')
  expect(cards[1].textContent).toContain('Your instructor will review your project within 5 Guam business days.')
  expect(cards[2].textContent).toContain('One written reply to your check card within 5 Guam business days.')
  expect(cards[3].textContent).toContain('No project review')
  expect(cards[3].textContent).not.toContain('business days')
})

it.each([
  ['terms', { data: null, errorCode: 'purchase_terms_required', error: 'Review the course terms.', errorPurchaseTerms: { version: 'pt-new', text: 'Placeholder new terms.' } }],
  ['a checkout link', { data: { url: '#first-course-checkout' } }],
])('drops %s that arrive after the buyer opens another course', async (_label, late) => {
  window.location.hash = ''
  state.auth.isSignedIn = true
  state.auth.user = { id: 1, email: 'buyer@example.com', community_policy: { version: '2026-08-17', accepted: true } }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [
    { ...offering, purchase_terms_required: false },
    { ...offering, id: 14, name: 'Second course', purchase_terms_required: false },
  ] } })
  let answer: (value: unknown) => void = () => {}
  state.startCourseCheckout.mockReturnValue(new Promise((resolve) => { answer = resolve }))
  await act(async () => root.render(
    <MemoryRouter initialEntries={['/courses']}>
      <Link to="/courses?offering_id=14">Open second course</Link>
      <CourseCatalog />
    </MemoryRouter>,
  ))
  await act(async () => [...container.querySelectorAll('button')].find(el => el.textContent?.includes('Continue to secure checkout'))!.click())
  expect(state.startCourseCheckout).toHaveBeenCalledWith(13)
  await act(async () => [...container.querySelectorAll('a')].find(el => el.textContent === 'Open second course')!.click())
  await act(async () => answer(late))
  expect(container.textContent).not.toContain('Placeholder new terms.')
  expect(container.textContent).toContain('Second course')
  expect(window.location.hash).toBe('')
})

it.each(['processing', 'needs_help'])('links to payment help for a %s checkout even after sales close', async (payment_state) => {
  state.auth.isSignedIn = true; state.auth.user = { id: 1 }
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [{ id: 20, cohort_id: 13, payment_state, checkout_closed: true }] } })
  await render('/courses?offering_id=13')
  expect(container.textContent).toContain('Check status and get help')
  expect(container.textContent).not.toContain('Continue to secure checkout')
  expect(container.querySelector('a[href*="purchase_id=20"]')).toBeTruthy()
})

it.each([false, true])('uses CSG guidelines before terms even without a CSG session (other school %s)', async otherSchool => {
  state.auth.isSignedIn = true
  state.auth.sessionErrorCode = otherSchool ? null : 'school_access_required'
  state.auth.sessionError = otherSchool ? null : 'School access required'
  state.auth.schoolSlug = otherSchool ? 'other' : null
  state.auth.user = otherSchool ? { id: 7, is_staff: true, community_policy: { accepted: true, version: 'other' } } : null
  const course = { ...offering, purchase_terms_required: true, purchase_terms_version: 'current', purchase_terms_text: 'Sample purchase terms' }
  state.getCourseOffering.mockResolvedValue({ data: { offering: course } })
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [], buyer: {
    id: 7, email: 'example@example.test', community_policy: { accepted: false, version: 'csg-current' },
  } } })
  state.acceptCheckoutGuidelines.mockResolvedValue({ data: { community_policy: { accepted: true } } })
  await act(async () => root.render(<MemoryRouter initialEntries={['/courses/course-python?offering_id=13&checkout=terms']}>
    <Routes><Route path="/courses/:slug" element={<CourseCatalog />} /></Routes>
  </MemoryRouter>))
  expect(container.textContent).toContain('Before class: our community guidelines')
  expect(container.textContent).not.toContain('School access required')
  expect(document.activeElement?.id).toBe('community-gate-title')
  await act(async () => container.querySelector<HTMLInputElement>('input[type=checkbox]')!.click())
  await act(async () => [...container.querySelectorAll('button')].find(b => b.textContent === 'Agree and continue')!.click())
  expect(state.acceptCheckoutGuidelines).toHaveBeenCalledWith('csg-current')
  expect(state.acceptCommunityPolicy).not.toHaveBeenCalled()
  expect(state.auth.syncSession).not.toHaveBeenCalled()
  expect(container.textContent).toContain('Sample purchase terms')
  expect(container.querySelectorAll('input[type=checkbox]:not(:checked)')).toHaveLength(2)
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})

it.each(['', '&checkout=terms'])('rechecks a brand-new buyer’s purchase when Back restores the page (%s)', async step => {
  state.auth.isSignedIn = true
  state.auth.sessionError = 'School access required'
  state.auth.sessionErrorCode = 'school_access_required'
  state.getCourseOffering.mockResolvedValue({ data: { offering: { ...offering, purchase_terms_required: true, purchase_terms_version: 'current', purchase_terms_text: 'Sample purchase terms' } } })
  const buyer = { id: 7, email: 'example@example.test', community_policy: { accepted: true, version: 'csg-current' } }
  state.getPendingCoursePurchases.mockResolvedValueOnce({ data: { purchases: [], buyer } })
  await act(async () => root.render(<MemoryRouter initialEntries={[`/courses/course-python?offering_id=13${step}`]}>
    <Routes><Route path="/courses/:slug" element={<CourseCatalog />} /></Routes>
  </MemoryRouter>))
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [{ id: 20, cohort_id: 13, can_resume: true }], buyer } })
  await act(async () => { window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true })) })
  expect(state.getPendingCoursePurchases).toHaveBeenCalledTimes(2)
  expect(container.textContent).toContain('Check enrollment confirmation')
  expect(container.textContent).not.toContain('Continue to secure checkout')
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})

it('offers sign-in and help when public sign-up is closed', async () => {
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [{ ...offering, signup_open: false, checkout_available: false }] } })
  await render()
  expect(container.textContent).toContain('Course sign-up is closed')
  expect(container.querySelector('main a[href^="/sign-in"]')).not.toBeNull()
  expect(container.querySelector('main a[href^="mailto:"]')).not.toBeNull()
  expect(container.querySelector('a[href^="/sign-up"]')).toBeNull()
})

it('offers account help before payment when checkout is refused', async () => {
  state.auth.isSignedIn = true
  state.auth.sessionErrorCode = 'school_access_required'
  state.getPendingCoursePurchases.mockResolvedValue({ status: 403, error: 'This account can’t buy a course.' })
  await render('/courses?offering_id=13&checkout=terms')
  expect(container.textContent).toContain('This account can’t buy a course.')
  expect(container.querySelector('main a[href^="mailto:"]')).not.toBeNull()
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})

it('keeps the catalog open when an account can’t buy, with help where the button goes', async () => {
  state.auth.isSignedIn = true
  state.auth.schoolSlug = 'other'
  state.auth.user = { id: 7, is_staff: false }
  state.getPendingCoursePurchases.mockResolvedValue({ status: 403, error: 'This account can’t buy a course.' })
  await render('/courses')
  expect(container.textContent).toContain('Python')
  expect(container.textContent).toContain('Ruby')
  expect(container.textContent).toContain('This account can’t buy a course.')
  expect(container.textContent).not.toContain('Checking your purchases')
})

it('says sign-up is closed when a new account is refused', async () => {
  state.auth.isSignedIn = true
  state.auth.sessionErrorCode = 'account_not_authorized'
  state.auth.sessionSignupClosed = true
  state.auth.sessionError = 'Ask an administrator to invite this email address.'
  await render('/courses?offering_id=13&checkout=terms')
  expect(container.querySelector('h1')?.textContent).toBe('Course sign-up is closed')
  expect(container.textContent).not.toContain('administrator')
})

it('gives account help, not closed sign-up, to an account refused for another reason', async () => {
  state.auth.isSignedIn = true
  state.auth.sessionErrorCode = 'account_not_authorized'
  state.auth.sessionError = 'Ask an administrator to invite this email address.'
  await render('/courses?offering_id=13&checkout=terms')
  expect(container.querySelector('h1')?.textContent).toBe('We can’t start checkout with this account')
  expect(container.textContent).toContain('administrator')
})

const Where = () => <p>{useLocation().search}</p>
it.each([true, false])('opens a course the buyer already has from another school (terms step %s)', async termsStep => {
  state.auth.isSignedIn = true
  state.auth.schools = [{ slug: 'other' }]
  state.auth.schoolSlug = 'other'
  state.auth.user = { id: 7, is_staff: true }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [{ ...offering, purchase_terms_required: true, purchase_terms_version: 'v1', purchase_terms_text: 'Sample purchase terms' }] } })
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [], enrolled_cohort_ids: [13], buyer: {
    id: 7, email: 'example@example.test', community_policy: { accepted: true, version: 'v1' },
  } } })
  await act(async () => root.render(<MemoryRouter initialEntries={[`/courses?offering_id=13${termsStep ? '&checkout=terms' : ''}`]}>
    <Routes><Route path="/courses" element={<CourseCatalog />} /><Route path="/dashboard" element={<Where />} /></Routes>
  </MemoryRouter>))
  expect(container.textContent).not.toContain('Sample purchase terms')
  expect(container.textContent).not.toContain('Continue to enrollment')
  const open = [...container.querySelectorAll('button')].find(b => b.textContent?.includes('Open course'))!
  await act(async () => open.click())
  expect(state.auth.syncSession).toHaveBeenCalledOnce()
  expect(container.textContent).toBe('?cohort_id=13&school_slug=csg')
})

it('stays where the buyer went if they leave while the course is loading', async () => {
  state.auth.isSignedIn = true
  state.auth.schools = [{ slug: 'other' }]
  state.auth.schoolSlug = 'other'
  state.auth.user = { id: 7, is_staff: true }
  let finish: (synced: boolean) => void = () => {}
  state.auth.syncSession.mockReturnValueOnce(new Promise(resolve => { finish = resolve }))
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [offering] } })
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [], enrolled_cohort_ids: [13], buyer: {
    id: 7, email: 'example@example.test', community_policy: { accepted: true, version: 'v1' },
  } } })
  await act(async () => root.render(<MemoryRouter initialEntries={['/courses?offering_id=13']}>
    <Link to="/elsewhere">Leave</Link>
    <Routes><Route path="/courses" element={<CourseCatalog />} /><Route path="/dashboard" element={<Where />} /><Route path="/elsewhere" element={<p>Elsewhere</p>} /></Routes>
  </MemoryRouter>))
  const open = [...container.querySelectorAll('button')].find(b => b.textContent?.includes('Open course'))!
  await act(async () => open.click())
  await act(async () => container.querySelector<HTMLAnchorElement>('a[href="/elsewhere"]')!.click())
  await act(async () => finish(true))
  expect(container.textContent).toContain('Elsewhere')
  expect(container.textContent).not.toContain('cohort_id=13')
})

it('never shows the staff preview to staff of another school', async () => {
  state.auth.isSignedIn = true
  state.auth.schoolSlug = 'other'
  state.auth.user = { id: 7, is_staff: true }
  state.getPendingCoursePurchases.mockResolvedValue({ status: 500, error: 'Unavailable' })
  await render('/courses')
  expect(container.textContent).not.toContain('Staff preview')
  expect(container.textContent).toContain('We couldn’t check your purchases')
})

it('offers a retry when the account couldn’t load', async () => {
  state.auth.isSignedIn = true
  state.auth.sessionError = 'Could not connect'
  await render('/courses?offering_id=13')
  expect(container.textContent).not.toContain('Checking your purchases')
  await act(async () => [...container.querySelectorAll('button')].find(b => b.textContent === 'Try again')!.click())
  expect(state.auth.syncSession).toHaveBeenCalledOnce()
})

it('does not tell a returning buyer the class is full when checkout may hold the last seat', async () => {
  state.auth.isSignedIn = true
  state.auth.user = { id: 1 }
  state.getCourseOfferings.mockResolvedValue({ data: { offerings: [{ ...offering, course_delivery: 'self_paced', sold_out: true, seat_limit: 3, seats_remaining: 0 }] } })
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [{ id: 20, cohort_id: 13 }] } })
  await render('/courses?offering_id=13')
  expect(container.textContent).toContain('All seats are taken or held for checkout')
  expect(container.textContent).not.toContain('Class full')
  expect(container.textContent).toContain('Check enrollment confirmation')
})
