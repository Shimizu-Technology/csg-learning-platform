// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { CourseCheckoutStatus } from './CourseCheckoutStatus'
const state = vi.hoisted(() => ({
  isSignedIn: true,
  isLoading: false,
  user: null as { id: number; email?: string; community_policy?: { version: string; accepted: boolean } } | null,
  getCourseCheckoutStatus: vi.fn(),
  startCourseCheckout: vi.fn(),
  acceptCommunityPolicy: vi.fn(),
  syncSession: vi.fn(),
  schoolSlug: null as string | null,
  selectSchool: vi.fn(),
}))
vi.mock('../../lib/api', () => ({ api: state }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ isSignedIn: state.isSignedIn, isLoading: state.isLoading, user: state.user, syncSession: state.syncSession, schoolSlug: state.schoolSlug, selectSchool: state.selectSchool }) }))
;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true
let root: Root, container: HTMLDivElement
const response = (status: string) => ({ data: { status, purchase_id: 20, cohort: { id: 13, name: 'Python' }, enrollment_id: status === 'fulfilled' ? 2 : null } })
beforeEach(() => {
  vi.useFakeTimers(); vi.clearAllMocks()
  state.isLoading = false
  state.isSignedIn = true
  state.user = null
  state.schoolSlug = null
  state.getCourseCheckoutStatus.mockResolvedValue(response('pending'))
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
})
afterEach(() => { act(() => root.unmount()); container.remove(); vi.useRealTimers() })
const render = async () => act(async () => root.render(<MemoryRouter><CourseCheckoutStatus purchaseId="20" /></MemoryRouter>))
it('polls pending until fulfilled, then stops and offers the exact course', async () => {
  await render()
  expect(container.textContent).toContain('Confirming your enrollment…')
  expect(container.textContent).toContain('before making another payment')
  state.getCourseCheckoutStatus.mockResolvedValue(response('fulfilled'))
  await act(async () => vi.advanceTimersByTimeAsync(2000))
  expect(container.textContent).toContain('You’re in')
  expect(container.querySelector('a[href="/dashboard?cohort_id=13"]')?.textContent).toBe('Open Python')
  expect(state.syncSession).toHaveBeenCalledOnce()
  await act(async () => vi.advanceTimersByTimeAsync(120000))
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledTimes(2)
})
it('keeps new-tab clicks on the course link for a buyer signed in to another school', async () => {
  state.schoolSlug = 'other-school'
  state.getCourseCheckoutStatus.mockResolvedValue(response('fulfilled'))
  await render()
  const link = container.querySelector<HTMLAnchorElement>('a[href="/dashboard?cohort_id=13&school_slug=csg"]')
  expect(link?.textContent).toBe('Open Python')
  const modified = new MouseEvent('click', { bubbles: true, cancelable: true, ctrlKey: true })
  await act(async () => { link?.dispatchEvent(modified) })
  expect(state.selectSchool).not.toHaveBeenCalled()
  state.selectSchool.mockResolvedValue(true)
  await act(async () => { link?.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, button: 0 })) })
  expect(state.selectSchool).toHaveBeenCalledWith('csg')
})
it('loads the new course before offering to open it', async () => {
  let finish: (synced: boolean) => void = () => {}
  state.syncSession.mockReturnValueOnce(new Promise(resolve => { finish = resolve }))
  state.getCourseCheckoutStatus.mockResolvedValue(response('fulfilled'))
  await render()
  expect(container.textContent).toContain('Confirming your enrollment…')
  expect(container.textContent).not.toContain('Open Python')
  await act(async () => finish(true))
  expect(container.textContent).toContain('Open Python')
})
it('bounds pending polling at one minute and retries without offering checkout', async () => {
  await render()
  await act(async () => vi.advanceTimersByTimeAsync(60000))
  expect(container.textContent).toContain('Still confirming — this can take a minute')
  const calls = state.getCourseCheckoutStatus.mock.calls.length
  await act(async () => vi.advanceTimersByTimeAsync(60000))
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledTimes(calls)
  expect(container.textContent).toContain('Contact support')
  state.getCourseCheckoutStatus.mockResolvedValue(response('fulfilled'))
  await act(async () => container.querySelector('button')!.click())
  expect(container.textContent).toContain('Open Python')
})
it.each(['failed', 'refunded'])('shows a recoverable %s state and stops polling', async (status) => {
  state.getCourseCheckoutStatus.mockResolvedValue(response(status))
  await render()
  expect(container.textContent).toContain(status === 'refunded' ? 'refunded' : 'couldn’t confirm')
  expect(container.textContent).toContain('Contact support')
  expect(container.textContent).toContain('Reference #20 · Python')
  expect(container.querySelector('a[href^="mailto:"]')?.getAttribute('href')).toContain('reference%20%2320')
  await act(async () => vi.advanceTimersByTimeAsync(10000))
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledOnce()
})
it('treats errors as uncertain rather than successful or another payment opportunity', async () => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: null, error: 'Not found' })
  await render()
  await act(async () => vi.advanceTimersByTimeAsync(60000))
  expect(container.textContent).toContain('Still confirming')
  expect(container.textContent).not.toContain('You’re in')
  expect(container.querySelector('a[href*="checkout.stripe"]')).toBeNull()
})
it('stops updates and polling on unmount', async () => {
  await render()
  await act(async () => root.render(null))
  await act(async () => vi.advanceTimersByTimeAsync(60000))
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledOnce()
})

it('shows a setup failure with a course retry destination and stops polling without asserting charge status', async () => {
  state.getCourseCheckoutStatus.mockResolvedValue(response('setup_failed'))
  await render()
  expect(container.textContent).toContain('We couldn’t start checkout')
  expect(container.textContent).toContain('No checkout session was started')
  expect(container.textContent).not.toContain('weren’t charged')
  expect(container.querySelector('a[href="/courses?offering_id=13"]')?.textContent).toBe('Try checkout again')
  await act(async () => vi.advanceTimersByTimeAsync(120000))
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledOnce()
})

it('does not poll a session-less uncertain creation or invite a fresh payment', async () => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('starting').data, can_resume: false } })
  await render()
  expect(container.textContent).toContain('Checking your checkout')
  expect(container.textContent).toContain('Contact support')
  await act(async () => vi.advanceTimersByTimeAsync(120000))
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledOnce()
  expect(container.querySelector('a[href="/courses?offering_id=13"]')).toBeNull()
})


it('resumes a session-less attempt explicitly and retains uncertainty on a lost response', async () => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('starting').data, can_resume: true } })
  state.startCourseCheckout.mockResolvedValue({ data: null, error: 'Status check needed' })
  await render()
  const resume = [...container.querySelectorAll('button')].find(el => el.textContent === 'Resume checkout')!
  expect(resume).toBeDefined()
  await act(async () => resume.click())
  expect(state.startCourseCheckout).toHaveBeenCalledWith(13)
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('Status check needed')
  expect(container.querySelector('a[href="/courses?offering_id=13"]')).toBeNull()
})

it('offers server-authorized continuation after cancel without claiming no charge was made', async () => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('pending').data, can_continue: true } })
  state.startCourseCheckout.mockResolvedValue({ error: 'Connection lost. Try continuing again.' })
  await act(async () => root.render(<MemoryRouter><CourseCheckoutStatus purchaseId="20" canceled /></MemoryRouter>))
  expect(container.textContent).toContain('Checkout wasn’t finished')
  expect(container.textContent).toContain('Checkout wasn’t confirmed yet')
  expect(container.textContent).not.toContain('haven’t been charged')
  const button = [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!
  await act(async () => button.click())
  expect(state.startCourseCheckout).toHaveBeenCalledWith(13)
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('Connection lost')
  await act(async () => vi.advanceTimersByTimeAsync(120000))
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledOnce()
})

it('blocks resuming checkout until community standards are accepted', async () => {
  state.user = { id: 1, email: 'learner@example.com', community_policy: { version: '2026-08-17', accepted: false } }
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('pending').data, can_continue: true } })
  const onRequire = vi.fn()
  await act(async () => root.render(<MemoryRouter><CourseCheckoutStatus purchaseId="20" canceled onRequireCommunityStandards={onRequire} /></MemoryRouter>))
  const button = [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!
  await act(async () => button.click())
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
  expect(onRequire).toHaveBeenCalledWith(13, '2026-08-17', true)
})

it('allows continuation of an expired session using the server renewal path', async () => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('failed').data, can_continue: true } })
  state.startCourseCheckout.mockResolvedValue({ error: 'Temporarily unavailable' })
  await render()
  const button = [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!
  await act(async () => button.click())
  expect(state.startCourseCheckout).toHaveBeenCalledWith(13)
})

it('prompts signed-out visitors to sign in instead of pretending to poll, preserving validated offering_id and offering_slug', async () => {
  state.isSignedIn = false
  await act(async () => root.render(<MemoryRouter><CourseCheckoutStatus purchaseId="20" slug="python-pilot" offeringId={13} /></MemoryRouter>))
  expect(container.textContent).toContain('Sign in to confirm your enrollment')
  expect(container.textContent).not.toContain('Confirming your enrollment…')
  const link = container.querySelector('a[href^="/sign-in"]')!
  expect(link.getAttribute('href')).toBe('/sign-in?checkout=return&purchase_id=20&offering_id=13&offering_slug=python-pilot')

  await act(async () => root.render(<MemoryRouter><CourseCheckoutStatus purchaseId="20" slug="../evil" offeringId={0} /></MemoryRouter>))
  const sanitizedLink = container.querySelector('a[href^="/sign-in"]')!
  expect(sanitizedLink.getAttribute('href')).toBe('/sign-in?checkout=return&purchase_id=20')
})

it('requires two unticked purchase terms boxes before continuing when status includes purchase_terms and resets on version change', async () => {
  state.user = { id: 1, email: 'learner@example.com', community_policy: { version: '2026-08-17', accepted: true } }
  state.getCourseCheckoutStatus.mockResolvedValue({
    data: {
      ...response('failed').data,
      can_continue: true,
      cohort: { ...response('failed').data.cohort, review_offer: 'project', instructor_response_target: 'within 5 Guam business days' },
      purchase_terms: { version: 'pt-status-v1', text: 'Placeholder status terms v1.' },
    },
  })
  state.startCourseCheckout.mockResolvedValueOnce({
    data: null,
    error: 'The course terms changed. Review the updated terms and confirm both boxes to continue.',
    errorCode: 'purchase_terms_required',
    errorPurchaseTerms: { version: 'pt-status-v2', text: 'Placeholder status terms v2.' },
    errorCourseReview: { review_offer: 'check_card', instructor_response_target: 'within 2 Guam business days' },
  })

  await render()
  expect(container.textContent).toContain('Your instructor will review your project within 5 Guam business days.')
  expect(container.textContent).toContain('Placeholder status terms v1.')
  const boxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
  expect(boxes).toHaveLength(2)
  expect(boxes[0].checked).toBe(false)
  expect(boxes[1].checked).toBe(false)
  const submit = [...container.querySelectorAll<HTMLButtonElement>('button')].find(el => el.textContent?.includes('Continue to secure checkout'))!
  expect(submit.disabled).toBe(true)

  // Ticking only the 18+ box keeps Continue disabled.
  await act(async () => boxes[1].click())
  expect(boxes[0].checked).toBe(false)
  expect(boxes[1].checked).toBe(true)
  expect(submit.disabled).toBe(true)
  await act(async () => boxes[1].click())

  await act(async () => boxes[0].click())
  expect(submit.disabled).toBe(true)
  await act(async () => boxes[1].click())
  expect(submit.disabled).toBe(false)

  await act(async () => submit.click())
  expect(state.startCourseCheckout).toHaveBeenCalledWith(13, { purchaseTermsVersion: 'pt-status-v1', confirmedAdult: true })
  expect(container.textContent).toContain('Placeholder status terms v2.')
  expect(container.textContent).toContain('One written reply to your check card within 2 Guam business days.')
  expect(container.textContent).not.toContain('review your project')
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('The course terms changed')
  expect(boxes[0].checked).toBe(false)
  expect(boxes[1].checked).toBe(false)
  expect(submit.disabled).toBe(true)
})

it('reveals purchase terms inline when continuing an open session fails with purchase_terms_required', async () => {
  state.user = { id: 1, email: 'learner@example.com', community_policy: { version: '2026-08-17', accepted: true } }
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('pending').data, can_continue: true } })
  state.startCourseCheckout.mockResolvedValue({
    data: null,
    error: 'Review and accept the course purchase terms before continuing.',
    errorCode: 'purchase_terms_required',
    errorPurchaseTerms: { version: 'pt-fresh-v1', text: 'Fresh terms after expiry.' },
  })

  await render()
  const button = [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!
  await act(async () => button.click())
  expect(container.textContent).toContain('Fresh terms after expiry.')
  const boxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
  expect(boxes).toHaveLength(2)
  expect(boxes.every(box => !box.checked)).toBe(true)
})

it('requests Community Guidelines before purchase terms on status when guidelines are unaccepted', async () => {
  state.user = { id: 1, email: 'learner@example.com', community_policy: { version: '2026-08-17', accepted: false } }
  state.getCourseCheckoutStatus.mockResolvedValue({
    data: {
      ...response('failed').data,
      can_continue: true,
      purchase_terms: { version: 'pt-status-v1', text: 'Placeholder status terms v1.' },
    },
  })
  const onRequire = vi.fn()
  await act(async () => root.render(<MemoryRouter><CourseCheckoutStatus purchaseId="20" onRequireCommunityStandards={onRequire} /></MemoryRouter>))
  expect(container.querySelectorAll('input[type="checkbox"]')).toHaveLength(0)
  const button = [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!
  await act(async () => button.click())
  expect(onRequire).toHaveBeenCalledWith(13, '2026-08-17', false)
})

it('handles 409 checkout_already_open on inline terms by reloading status with the open-checkout notice', async () => {
  state.user = { id: 1, email: 'learner@example.com', community_policy: { version: '2026-08-17', accepted: true } }
  state.getCourseCheckoutStatus
    .mockResolvedValueOnce({
      data: {
        ...response('failed').data,
        can_continue: true,
        purchase_terms: { version: 'pt-v2', text: 'Terms v2.' },
      },
    })
    .mockResolvedValueOnce({
      data: { ...response('pending').data, can_continue: true },
    })
  state.startCourseCheckout
    .mockResolvedValueOnce({
      data: null,
      status: 409,
      errorCode: 'checkout_already_open',
      error: 'You already have a checkout open. It uses the terms you agreed to when you started it.',
    })
    .mockResolvedValueOnce({ data: null, error: 'Stubbed redirect check' })

  await render()
  const boxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
  await act(async () => boxes[0].click())
  await act(async () => boxes[1].click())
  const submit = [...container.querySelectorAll<HTMLButtonElement>('button')].find(el => el.textContent?.includes('Continue to secure checkout'))!
  await act(async () => submit.click())

  expect(container.textContent).toContain('You already have a checkout open. It uses the terms you agreed to when you started it.')
  expect(container.querySelectorAll('input[type="checkbox"]')).toHaveLength(0)
  const resumeBtn = [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!
  await act(async () => resumeBtn.click())
  expect(state.startCourseCheckout).toHaveBeenLastCalledWith(13)
})

it('focuses the inline terms heading only when opened by user action or when a replacement version arrives', async () => {
  const scrollIntoView = vi.fn()
  Element.prototype.scrollIntoView = scrollIntoView
  state.user = { id: 1, email: 'learner@example.com', community_policy: { version: '2026-08-17', accepted: true } }

  // Passive load on status page does not steal focus.
  state.getCourseCheckoutStatus.mockResolvedValue({
    data: {
      ...response('failed').data,
      can_continue: true,
      purchase_terms: { version: 'pt-passive-v1', text: 'Passive terms v1.' },
    },
  })
  await render()
  const passiveHeading = container.querySelector<HTMLHeadingElement>('h3')!
  expect(passiveHeading.tabIndex).toBe(-1)
  expect(document.activeElement).not.toBe(passiveHeading)
  expect(scrollIntoView).not.toHaveBeenCalled()

  // Opening inline terms from clicking Continue checkout moves focus and scrolls.
  await act(async () => root.unmount())
  root = createRoot(container)
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('pending').data, can_continue: true } })
  state.startCourseCheckout
    .mockResolvedValueOnce({
      data: null,
      error: 'Review and accept the course purchase terms before continuing.',
      errorCode: 'purchase_terms_required',
      errorPurchaseTerms: { version: 'pt-action-v1', text: 'Action terms v1.' },
    })
    .mockResolvedValueOnce({ data: null, error: 'Unrelated error' })
    .mockResolvedValueOnce({
      data: null,
      error: 'The course terms changed.',
      errorCode: 'purchase_terms_required',
      errorPurchaseTerms: { version: 'pt-action-v2', text: 'Action terms v2.' },
    })

  await render()
  const continueBtn = [...container.querySelectorAll('button')].find(el => el.textContent === 'Continue checkout')!
  await act(async () => continueBtn.click())
  const inlineHeading = container.querySelector<HTMLHeadingElement>('h3')!
  expect(document.activeElement).toBe(inlineHeading)
  expect(scrollIntoView).toHaveBeenCalledTimes(1)
  expect(scrollIntoView).toHaveBeenLastCalledWith({ block: 'start', behavior: 'auto' })

  // Unrelated error keeps focus where the user was.
  const boxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
  await act(async () => boxes[0].click())
  await act(async () => boxes[1].click())
  const submit = [...container.querySelectorAll<HTMLButtonElement>('button')].find(el => el.textContent?.includes('Continue to secure checkout'))!
  await act(async () => submit.focus())
  await act(async () => submit.click())
  expect(document.activeElement).toBe(submit)
  expect(scrollIntoView).toHaveBeenCalledTimes(1)

  // Replacement version focuses the inline heading again.
  await act(async () => submit.click())
  expect(document.activeElement).toBe(inlineHeading)
  expect(scrollIntoView).toHaveBeenCalledTimes(2)
  expect(scrollIntoView).toHaveBeenLastCalledWith({ block: 'start', behavior: 'auto' })
})

it.each(['starting', 'setup_failed'])('offers no checkout action after sales close (%s)', async status => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response(status).data, checkout_closed: true, can_resume: false, can_continue: false } })
  await render()
  expect(container.textContent).toContain('Not open yet')
  expect(container.textContent).not.toMatch(/Resume checkout|Continue checkout|Try checkout again/)
})

it.each([
  ['pending', 'Confirming your enrollment'],
  ['failed', 'We couldn’t confirm your course access'],
])('still answers a returning buyer about their payment after sales close (%s)', async (status, heading) => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response(status).data, checkout_closed: true, can_resume: false, can_continue: false } })
  await render()
  expect(container.textContent).toContain(heading)
  expect(container.textContent).not.toMatch(/Not open yet|Resume checkout|Continue checkout|Try checkout again/)
})

it.each(['pending', 'failed'])('says a canceled checkout can’t continue after sales close (%s)', async status => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response(status).data, checkout_closed: true, can_resume: false, can_continue: false } })
  await act(async () => root.render(<MemoryRouter><CourseCheckoutStatus purchaseId="20" canceled /></MemoryRouter>))
  expect(container.textContent).toContain('Not open yet')
  expect(container.textContent).toContain('If you already paid')
})

it.each(['processing', 'needs_help'])('offers a status check and support without a second checkout for %s', async (status) => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response(status).data, can_continue: true } })
  await render()
  expect(container.textContent).toContain(status === 'processing' ? 'Your payment is being confirmed' : 'We need to check your last payment')
  expect(container.textContent).toContain('Contact support')
  expect(container.textContent).not.toContain('Continue checkout')
  state.getCourseCheckoutStatus.mockResolvedValue(response('fulfilled'))
  await act(async () => container.querySelector('button')!.click())
  expect(container.textContent).toContain('Open Python')
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})

it('explains a failed bank payment and keeps a refused retry visible', async () => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('failed').data, bank_failed: true, can_continue: true } })
  state.startCourseCheckout.mockResolvedValue({ status: 422, error: 'Please contact support first.' })
  await render()
  expect(container.textContent).toContain('didn’t go through')
  expect(container.textContent).toContain('Nothing was charged')
  await act(async () => container.querySelector('button')!.click())
  expect(container.textContent).toContain('Please contact support first.')
})

it('checks a refund again without repeating the previous checkout error', async () => {
  state.getCourseCheckoutStatus.mockResolvedValueOnce({ data: { ...response('failed').data, can_continue: true } })
    .mockResolvedValue(response('refunded'))
  state.startCourseCheckout.mockResolvedValue({ status: 422, error: 'Please contact support first.' })
  await render()
  await act(async () => container.querySelector('button')!.click())
  expect(container.textContent).toContain('Please contact support first.')
  expect(container.querySelector('button')!.textContent).toBe('Check status')
  await act(async () => container.querySelector('button')!.click())
  expect(container.textContent).not.toContain('Please contact support first.')
  expect(state.startCourseCheckout).toHaveBeenCalledOnce()
})

it('waits for authentication before checking the first payment return', async () => {
  state.isLoading = true
  await render()
  expect(state.getCourseCheckoutStatus).not.toHaveBeenCalled()
  state.isLoading = false
  await render()
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledOnce()
})

it('shows the next safe minute in Guam and refreshes at expiry without opening checkout', async () => {
  vi.setSystemTime(new Date('2027-01-01T13:59:30Z'))
  state.getCourseCheckoutStatus.mockResolvedValueOnce({ data: { ...response('starting').data, retry_at: '2027-01-01T14:00:15Z' } })
    .mockResolvedValue({ data: { ...response('starting').data, can_continue: true } })
  await render()
  expect(container.textContent).toContain('Jan 2, 2027, 12:01 AM ChST.')
  expect(container.textContent).toContain('Check status')
  expect(container.textContent).toContain('Contact support')
  expect(container.textContent).not.toContain('Continue checkout')
  await act(async () => vi.advanceTimersByTimeAsync(45_000))
  expect(container.textContent).not.toContain('12:01 AM')
  expect(container.textContent).toContain('Continue checkout')
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})

it('warns once when continuing turns out to need help', async () => {
  state.getCourseCheckoutStatus.mockResolvedValueOnce({ data: { ...response('starting').data, can_continue: true } })
    .mockResolvedValue({ data: { ...response('needs_help').data } })
  state.startCourseCheckout.mockResolvedValue({ error: 'We need to check your last payment. Contact support before paying again.', status: 422 })
  await render()
  await act(async () => [...container.querySelectorAll('button')].find(button => button.textContent === 'Continue checkout')!.click())
  expect(container.textContent!.match(/We need to check your last payment/g)).toHaveLength(1)
  expect(container.textContent).toContain('Contact support')
})

it('shows the retry time even when the phone’s clock is fast', async () => {
  vi.setSystemTime(new Date('2027-01-01T15:00:00Z'))
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('starting').data, retry_at: '2027-01-01T14:00:00Z' } })
  await render()
  expect(container.textContent).toContain('You can try again after Jan 2, 2027, 12:00 AM ChST.')
  expect(container.textContent).toContain('Check status')
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledOnce()
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('starting').data, can_continue: true } })
  await act(async () => vi.advanceTimersByTimeAsync(30_000))
  expect(container.textContent).toContain('Continue checkout')
})

it('checks again when a sleeping tab wakes, without hiding the wait message', async () => {
  vi.setSystemTime(new Date('2027-01-01T13:30:00Z'))
  state.getCourseCheckoutStatus.mockResolvedValueOnce({ data: { ...response('starting').data, retry_at: '2027-01-01T14:00:00Z' } })
  await render()
  let finish: (value: unknown) => void = () => {}
  state.getCourseCheckoutStatus.mockReturnValue(new Promise(resolve => { finish = resolve }))
  await act(async () => { document.dispatchEvent(new Event('visibilitychange')) })
  expect(state.getCourseCheckoutStatus).toHaveBeenCalledTimes(2)
  expect(container.textContent).toContain('You can try again after')
  await act(async () => finish({ data: { ...response('starting').data, can_continue: true } }))
  expect(container.textContent).toContain('Continue checkout')
})

it('shows terms that appear after the last try is settled as the next step, not an error', async () => {
  const terms = { version: 'current', text: 'Old terms' }
  state.getCourseCheckoutStatus.mockResolvedValueOnce({ data: { ...response('starting').data, can_continue: true } })
    .mockResolvedValue({ data: { ...response('failed').data, checkout_expired: true, can_continue: true, purchase_terms: { version: 'newer', text: 'Current terms' } } })
  state.startCourseCheckout.mockResolvedValue({ error: 'Review and accept the terms.', errorCode: 'purchase_terms_required', errorPurchaseTerms: terms, status: 422 })
  await render()
  await act(async () => { [...container.querySelectorAll('button')].find(button => button.textContent === 'Continue checkout')?.click() })
  expect(container.querySelector('h2')?.textContent).toBe('Your checkout ended')
  expect(container.textContent).toContain('Current terms')
  expect(container.querySelector('[role=alert]')).toBeNull()
})

it('tells a returning buyer the class is full instead of asking for terms', async () => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { ...response('failed').data, sold_out: true } })
  await render()
  expect(container.querySelector('h2')?.textContent).toBe('This class is full')
  expect(container.textContent).toContain('nothing was charged')
  expect(container.textContent).toContain('join the waitlist')
  expect(container.querySelector('input[type=checkbox]')).toBeNull()
  expect(container.textContent).not.toContain('Continue checkout')
})

it('offers fresh unchecked terms after a confirmed expiry', async () => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: {
    ...response('failed').data, checkout_expired: true, can_continue: true,
    purchase_terms: { version: 'current', text: 'Current terms' },
  } })
  await render()
  expect(container.textContent).toContain('Your checkout ended')
  expect(container.textContent).toContain('Review the course terms below to start again.')
  expect(container.querySelectorAll('input[type=checkbox]:not(:checked)')).toHaveLength(2)
  expect(state.startCourseCheckout).not.toHaveBeenCalled()
})
