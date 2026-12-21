// @vitest-environment jsdom
import { TestRouter } from '../../test/TestRouter'
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { CourseOfferingSettings } from './CourseOfferingSettings'
import { SetupWizard } from './SetupWizard'
import type { CohortDetail, CourseOfferingTerms } from '../../types/api'
const api = vi.hoisted(() => ({ getCohortInstructorAssignments: vi.fn(), getCurricula: vi.fn(), getUsers: vi.fn(), updateCohort: vi.fn(), getSetupReadiness: vi.fn(), verifyOfferingPrice: vi.fn() }))
vi.mock('../../lib/api', () => ({ api }))
let root: Root, container: HTMLDivElement
const stamp = { stripe_price_id: 'price_python', price_cents: 14900, verified_at: '2026-11-24T02:00:00Z' }
const cohort: CourseOfferingTerms & { id: number } = {
  id: 13, public_checkout_enabled: false, public_price_cents: 14900, stripe_price_id: 'price_python', support_instructor_id: 9,
  self_paced_access_months: 12, self_paced_support_weeks: 6,
  offering_price_verified: stamp,
  offering_readiness: { curriculum_assigned: true, price_set: true, price_verified: true, support_instructor_set: true, published_content: true, cohort_active: true },
}
const onSaved = vi.fn()
const schoolCheckoutEnabled = { enabled: true, stripe_configured: true, webhook_configured: true }
const schoolCheckoutDisabled = { enabled: false, stripe_configured: false, webhook_configured: false }
beforeEach(() => {
  vi.clearAllMocks()
  api.getCohortInstructorAssignments.mockResolvedValue({ data: { instructors: [{ id: 9, full_name: 'Assigned instructor' }] } })
  api.getCurricula.mockResolvedValue({ data: { curricula: [] } })
  api.getUsers.mockResolvedValue({ data: { users: [] } })
  api.getSetupReadiness.mockResolvedValue({ data: { readiness: { ...cohort.offering_readiness, catalog_copy: false, school_checkout_enabled: true },
    school_checkout: schoolCheckoutEnabled, errors: [] } })
  api.updateCohort.mockResolvedValue({ data: { cohort } })
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
})
afterEach(() => { act(() => root.unmount()); container.remove() })
const render = async (value = cohort) => act(async () => root.render(<TestRouter><CourseOfferingSettings cohort={value} onSaved={onSaved} /></TestRouter>))
const waitForReadiness = () => act(async () => { await new Promise(resolve => setTimeout(resolve, 300)) })
const checkoutToggle = () => container.querySelector<HTMLInputElement>('input[type="checkbox"]:not(#offering-unlisted)')
it.each(['error', 'rejection'])('stages marketing independently of instructor loading (%s)', async failure => {
  if (failure === 'error') api.getCohortInstructorAssignments.mockResolvedValue({ error: 'Unavailable' })
  else api.getCohortInstructorAssignments.mockRejectedValue(new Error('Offline'))
  const onDraftChange = vi.fn()
  await act(async () => root.render(<TestRouter><CourseOfferingSettings cohort={cohort} onSaved={onSaved} onDraftChange={onDraftChange} /></TestRouter>))
  const field = [...container.querySelectorAll('label')].find(el => el.textContent?.startsWith('Public title'))!.querySelector('input')!
  await act(async () => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(field, 'Keep this draft'); field.dispatchEvent(new Event('input', { bubbles: true })) })
  expect(onDraftChange).toHaveBeenLastCalledWith({ public_title: 'Keep this draft' })
  expect(container.textContent).toContain('Course copy can still be saved')
  expect((container.querySelector('select') as HTMLSelectElement).disabled).toBe(true)
  await waitForReadiness()
  expect(checkoutToggle()?.disabled).toBe(true)
})
it('shows readiness and keeps checkout off by default', async () => {
  await render()
  expect(container.textContent).toContain('Ready: Selected modules contain a published lesson with content')
  await waitForReadiness()
  expect(checkoutToggle()?.checked).toBe(false)
  expect(container.textContent).toContain('Existing purchasers keep their agreed access dates')
  expect(container.querySelectorAll('select option')).toHaveLength(2)
})
it('explains missing readiness and prevents checkout visibility', async () => {
  await render({ ...cohort, offering_readiness: { ...cohort.offering_readiness, published_content: false } })
  expect(container.textContent).toContain('Needed: Selected modules contain a published lesson with content')
  await waitForReadiness()
  expect(checkoutToggle()?.disabled).toBe(true)
})
it('saves all offering terms and refreshes server readiness', async () => {
  await render()
  await act(async () => {
    const input = container.querySelector('input[type="number"]')!
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, '199.50')
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await act(async () => container.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
  expect(api.updateCohort).toHaveBeenCalledWith(13, expect.objectContaining({ public_price_cents: 19950, stripe_price_id: 'price_python', support_instructor_id: 9, self_paced_access_months: 12, self_paced_support_weeks: 6 }))
  expect(api.updateCohort.mock.calls[0][1]).not.toHaveProperty('public_checkout_enabled')
  expect(onSaved).toHaveBeenCalledOnce()
  expect(container.textContent).toContain('Course offering saved')
})
it('keeps the draft and shows server validation errors', async () => {
  api.updateCohort.mockResolvedValue({ data: null, error: 'Support instructor must be assigned' })
  await render()
  await act(async () => container.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('must be assigned')
  expect((container.querySelector('select') as HTMLSelectElement).value).toBe('9')
  expect(onSaved).not.toHaveBeenCalled()
})

it('links catalog preview and every readiness item to its repair location', async () => {
  await render()
  expect(container.querySelector('a[href="/courses?offering_id=13"]')?.textContent).toBe('View in catalog')
  const links = [...container.querySelectorAll('li a')].map(link => link.getAttribute('href'))
  expect(links).toEqual(['/admin/content?open=', '/#offering-price', '/#offering-stripe-price', '/admin/cohorts/13?tab=team', '/admin/content?open=', '/#cohort-status', '/#offering-public-title', '/#offering-school-checkout'])
  expect(container.querySelector('#offering-price')).not.toBeNull()
  expect(container.querySelector('#offering-public-title')?.tagName).toBe('INPUT')
  expect(container.querySelector('#offering-school-checkout')?.textContent).toContain('School checkout status')
})

it('stages offering edits for the cohort save without a second save button', async () => {
  const onDraftChange = vi.fn()
  await act(async () => root.render(<TestRouter><CourseOfferingSettings cohort={cohort} onSaved={onSaved} onDraftChange={onDraftChange} /></TestRouter>))
  await act(async () => { const input = container.querySelector('#offering-price')!; Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, '299'); input.dispatchEvent(new Event('input', { bubbles: true })) })
  expect(onDraftChange).toHaveBeenLastCalledWith(expect.objectContaining({ public_price_cents: 29900 }))
  expect(container.textContent).not.toContain('Save course offering'); expect(api.updateCohort).not.toHaveBeenCalled()
})

it('leaves an archived checkout offering clean and stages only the edited price', async () => {
  const onDraftChange = vi.fn()
  const archived = { ...cohort, public_checkout_enabled: true, offering_readiness: { ...cohort.offering_readiness, cohort_active: false } }
  await act(async () => root.render(<TestRouter><CourseOfferingSettings cohort={archived} onSaved={onSaved} onDraftChange={onDraftChange} /></TestRouter>))
  expect(onDraftChange).toHaveBeenLastCalledWith({})
  expect(api.updateCohort).not.toHaveBeenCalled()
  await act(async () => { const input = container.querySelector('#offering-price')!; Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, '299'); input.dispatchEvent(new Event('input', { bubbles: true })) })
  expect(onDraftChange).toHaveBeenLastCalledWith({ public_price_cents: 29900 })
})

it('F8 hides verification and publishing in both setup screens when school checkout is disabled', async () => {
  const draft = { ...cohort, offering_price_verified: null }
  api.getSetupReadiness.mockResolvedValue({ data: { readiness: { ...cohort.offering_readiness, price_verified: false, catalog_copy: false, school_checkout_enabled: false },
    school_checkout: schoolCheckoutDisabled, errors: [] } })
  await render(draft)
  await waitForReadiness()
  expect(api.getSetupReadiness).toHaveBeenCalledWith(13, expect.objectContaining({ stripe_price_id: 'price_python' }))
  expect(container.textContent).toContain('Needed: Public title, description and image set')
  expect(container.textContent).toContain('Needed: School checkout is on')
  expect(container.textContent).toContain('Paid checkout isn’t set up for this school.')
  expect(container.textContent).not.toContain('Verify price in Stripe')
  expect(checkoutToggle()).toBeNull()
  await act(async () => container.querySelector<HTMLButtonElement>('button[type="submit"]')!.click())
  expect(api.updateCohort.mock.calls[0][1]).not.toHaveProperty('public_checkout_enabled')

  const wizardCohort: CohortDetail = {
    review_offer: 'check_card', instructor_response_target: 'within 3 Guam business days',
    ...draft, name: 'Synthetic cohort', students: [], modules: [], curriculum_id: 1, curriculum_name: 'Synthetic curriculum',
    cohort_type: 'bootcamp', start_date: '2026-12-01', end_date: null, github_organization_name: null,
    repository_name: null, requires_github: false, status: 'active', settings: {}, enrolled_count: 0, active_count: 0, announcements: [],
  }
  await act(async () => root.render(<TestRouter><SetupWizard cohort={wizardCohort} onSaved={onSaved} /></TestRouter>))
  await waitForReadiness()
  const step = (name: string) => [...container.querySelectorAll('nav button')].find(button => button.textContent === name) as HTMLButtonElement
  await act(async () => step('Catalog page').click())
  expect(container.textContent).toContain('One written reply to your check card within 3 Guam business days.')
  await act(async () => step('Pricing').click())
  expect(container.textContent).toContain('Paid checkout isn’t set up for this school.')
  expect(container.textContent).not.toContain('Verify the saved price')
  await act(async () => step('Publish').click())
  expect(container.textContent).not.toContain('Publish course')
  expect(api.verifyOfferingPrice).not.toHaveBeenCalled()
  expect(api.updateCohort).toHaveBeenCalledOnce()
})

it('edits the remaining public marketing fields without implicitly writing checkout visibility', async () => {
  await render({ ...cohort, public_checkout_enabled: true })
  for (const [label, value] of [['What learners will learn', 'Explain your own code'], ['Estimated duration', '6 hours'], ['Prerequisites', 'A browser'], ['Course preview', 'Try a counter']]) {
    const control = [...container.querySelectorAll('label')].find(el => el.textContent?.startsWith(label))!.querySelector('input,textarea')!
    await act(async () => { Object.getOwnPropertyDescriptor(control.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype, 'value')!.set!.call(control, value); control.dispatchEvent(new Event('input', { bubbles: true })) })
  }
  await act(async () => container.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
  expect(api.updateCohort).toHaveBeenCalledWith(13, expect.objectContaining({ public_outcomes: 'Explain your own code', public_duration: '6 hours', public_prerequisites: 'A browser', public_preview: 'Try a counter' }))
  expect(api.updateCohort.mock.calls[0][1]).not.toHaveProperty('public_checkout_enabled')
})

it('uses unsaved public copy to refresh readiness and enable checkout in this form', async () => {
  api.getSetupReadiness.mockImplementation(async (_id, patch) => ({ data: { readiness: { ...cohort.offering_readiness, school_checkout_enabled: true, catalog_copy: Boolean(patch.public_title && patch.public_description && patch.public_image_url) }, school_checkout: schoolCheckoutEnabled, errors: [] } }))
  await render()
  for (const [label, value] of [['Public title', 'Public course'], ['Description', 'Learn something'], ['Image URL (HTTPS)', 'https://example.test/course.png']]) {
    const control = [...container.querySelectorAll('label')].find(el => el.textContent?.startsWith(label))!.querySelector('input,textarea')!
    await act(async () => { Object.getOwnPropertyDescriptor(control.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype, 'value')!.set!.call(control, value); control.dispatchEvent(new Event('input', { bubbles: true })) })
  }
  await act(async () => { await new Promise(resolve => setTimeout(resolve, 300)) })
  expect(api.getSetupReadiness).toHaveBeenLastCalledWith(13, expect.objectContaining({ public_title: 'Public course', public_description: 'Learn something', public_image_url: 'https://example.test/course.png' }))
  expect((container.querySelector('[type="checkbox"]') as HTMLInputElement).disabled).toBe(false)
  expect(api.updateCohort).not.toHaveBeenCalled()
})

it('validates and stages seat limit and unlisted toggle for guided cohorts without self-paced duration fields', async () => {
  const onDraftChange = vi.fn()
  await act(async () => root.render(<TestRouter><CourseOfferingSettings cohort={{ ...cohort, seat_limit: 15, seats_taken: 4, seats_remaining: 11, sold_out: false, unlisted: false, public_slug: 'python-pilot' }} courseDelivery="guided" onSaved={onSaved} onDraftChange={onDraftChange} /></TestRouter>))
  expect(container.textContent).not.toContain('Lesson access (months)')
  expect(container.textContent).not.toContain('Help period (weeks)')
  expect(container.textContent).toContain('Currently 4 of 15 seats occupied')

  const seatInput = container.querySelector('#offering-seat-limit') as HTMLInputElement
  await act(async () => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(seatInput, '0'); seatInput.dispatchEvent(new Event('input', { bubbles: true })) })
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('at least 1')

  await act(async () => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(seatInput, '20'); seatInput.dispatchEvent(new Event('input', { bubbles: true })) })
  expect(container.querySelector('[role="alert"]')).toBeNull()
  expect(onDraftChange).toHaveBeenLastCalledWith({ seat_limit: 20 })

  const unlistedBox = container.querySelector('#offering-unlisted') as HTMLInputElement
  await act(async () => { unlistedBox.click() })
  expect(onDraftChange).toHaveBeenLastCalledWith({ seat_limit: 20, unlisted: true })
  expect(container.querySelector('a[href="/courses/python-pilot"]')).not.toBeNull()
})

it('requires a verified price and reports the live amount after verification', async () => {
  const draft = { ...cohort, offering_price_verified: null, offering_readiness: { ...cohort.offering_readiness, price_verified: false } }
  api.getSetupReadiness.mockResolvedValue({ data: { readiness: { ...cohort.offering_readiness, catalog_copy: true, school_checkout_enabled: true }, school_checkout: schoolCheckoutEnabled, errors: [] } })
  api.verifyOfferingPrice.mockResolvedValue({ data: { offering_price_verified: stamp } })
  await render(draft)
  await act(async () => { await new Promise(resolve => setTimeout(resolve, 300)) })
  const checkout = container.querySelector<HTMLInputElement>('input[type="checkbox"]')!
  expect(checkout.disabled).toBe(true)
  const verify = [...container.querySelectorAll('button')].find(button => button.textContent === 'Verify price in Stripe')!
  await act(async () => verify.click())
  expect(api.verifyOfferingPrice).toHaveBeenCalledWith(13)
  expect(container.textContent).toContain('Verified in Stripe · $149.00 USD')
  await act(async () => { await new Promise(resolve => setTimeout(resolve, 300)) })
  expect(checkout.disabled).toBe(false)
})

it('shows the exact Stripe failure and asks to save price edits before verification', async () => {
  const draft = { ...cohort, offering_price_verified: null }
  api.verifyOfferingPrice.mockResolvedValue({ error: 'Stripe price is $199.00 USD, but display price is $149.00 USD.' })
  await render(draft)
  await waitForReadiness()
  const verify = [...container.querySelectorAll('button')].find(button => button.textContent === 'Verify price in Stripe')!
  await act(async () => verify.click())
  expect(container.querySelector('[role="alert"]')?.textContent).toBe('Stripe price is $199.00 USD, but display price is $149.00 USD.')
  const stripeId = container.querySelector<HTMLInputElement>('#offering-stripe-price')!
  await act(async () => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(stripeId, 'price_replacement'); stripeId.dispatchEvent(new Event('input', { bubbles: true })) })
  expect(verify.disabled).toBe(true)
  expect(container.textContent).toContain('Save the course offering to verify this price.')
  expect(container.querySelector('[role="alert"]')).toBeNull()
})

it('uses the trimmed Stripe Price ID in the readiness hint and saves it without whitespace', async () => {
  await render()
  await waitForReadiness()
  const stripeId = container.querySelector<HTMLInputElement>('#offering-stripe-price')!
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(stripeId, 'price_replacement ')
    stripeId.dispatchEvent(new Event('input', { bubbles: true }))
  })
  expect(stripeId.checkValidity()).toBe(true)
  expect(container.textContent).toContain('Save the course offering to verify this price.')
  await act(async () => container.querySelector<HTMLButtonElement>('button[type="submit"]')!.click())
  expect(api.updateCohort).toHaveBeenCalledWith(13, expect.objectContaining({ stripe_price_id: 'price_replacement' }))
})

it.each([['#offering-price', '199.00'], ['#offering-stripe-price', 'price_changed']])('clears the verified badge and prevents enabling checkout while editing %s', async (selector, value) => {
  await render()
  await waitForReadiness()
  const control = container.querySelector<HTMLInputElement>(selector)!
  expect(container.textContent).toContain('Verified in Stripe')
  await act(async () => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(control, value); control.dispatchEvent(new Event('input', { bubbles: true })) })
  expect(container.textContent).not.toContain('Verified in Stripe')
  expect(container.textContent).toContain('Save the course offering to verify this price.')
  expect(container.querySelector<HTMLInputElement>('input[type="checkbox"]')!.disabled).toBe(true)
})

it('shows course purchase terms editor and readiness check for CSG self-paced offerings and hides it for guided', async () => {
  const withTermsCohort = {
    ...cohort,
    purchase_terms_text: '',
    purchase_terms_version: null,
    offering_readiness: { ...cohort.offering_readiness, purchase_terms_set: false },
  }
  api.getSetupReadiness.mockImplementation(async (_id, patch) => ({
    data: {
      readiness: {
        ...cohort.offering_readiness,
        purchase_terms_set: Boolean(String(patch.purchase_terms_text || '').trim()),
        catalog_copy: true,
        school_checkout_enabled: true,
      },
      school_checkout: schoolCheckoutEnabled,
      errors: [],
    },
  }))
  await render(withTermsCohort)
  await waitForReadiness()
  expect(container.textContent).toContain('Needed: Course purchase terms written')
  expect(checkoutToggle()?.disabled).toBe(true)

  const termsField = container.querySelector<HTMLTextAreaElement>('#offering-purchase-terms')!
  expect(termsField).not.toBeNull()
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(termsField, 'Placeholder terms text.')
    termsField.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await waitForReadiness()
  expect(api.getSetupReadiness).toHaveBeenLastCalledWith(13, expect.objectContaining({ purchase_terms_text: 'Placeholder terms text.' }))
  expect(container.textContent).toContain('Ready: Course purchase terms written')
  expect(checkoutToggle()?.disabled).toBe(false)

  await act(async () => container.querySelector<HTMLButtonElement>('button[type="submit"]')!.click())
  expect(api.updateCohort).toHaveBeenCalledWith(13, expect.objectContaining({ purchase_terms_text: 'Placeholder terms text.' }))

  // Guided offering hides purchase terms.
  api.getSetupReadiness.mockResolvedValue({
    data: {
      readiness: { ...cohort.offering_readiness, catalog_copy: true, school_checkout_enabled: true },
      school_checkout: schoolCheckoutEnabled,
      errors: [],
    },
  })
  await act(async () => root.render(<TestRouter><CourseOfferingSettings cohort={cohort} courseDelivery="guided" onSaved={onSaved} /></TestRouter>))
  await waitForReadiness()
  expect(container.querySelector('#offering-purchase-terms')).toBeNull()
  expect(container.textContent).not.toContain('Course purchase terms written')
})

it('keeps the terms box and its draft in place while readiness refreshes on an offering switched to self-paced', async () => {
  // The saved offering is guided, so its saved readiness has no purchase terms entry.
  api.getSetupReadiness.mockResolvedValue({
    data: {
      readiness: { ...cohort.offering_readiness, purchase_terms_set: false, catalog_copy: true, school_checkout_enabled: true },
      school_checkout: schoolCheckoutEnabled,
      errors: [],
    },
  })
  const onDraftChange = vi.fn()
  await act(async () => root.render(<TestRouter><CourseOfferingSettings cohort={cohort} courseDelivery="self_paced" onSaved={onSaved} onDraftChange={onDraftChange} /></TestRouter>))
  await waitForReadiness()

  const termsField = container.querySelector<HTMLTextAreaElement>('#offering-purchase-terms')!
  termsField.focus()
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(termsField, 'Placeholder terms text.')
    termsField.dispatchEvent(new Event('input', { bubbles: true }))
  })
  expect(container.querySelector('#offering-purchase-terms')).toBe(termsField)
  expect(document.activeElement).toBe(termsField)
  expect(onDraftChange).toHaveBeenLastCalledWith(expect.objectContaining({ purchase_terms_text: 'Placeholder terms text.' }))
})

it('never opens sales from the settings save on an offering just switched to self-paced', async () => {
  api.getSetupReadiness.mockResolvedValue({
    data: { readiness: { ...cohort.offering_readiness, purchase_terms_set: true, catalog_copy: true, school_checkout_enabled: true }, school_checkout: schoolCheckoutEnabled, errors: [] },
  })
  const onDraftChange = vi.fn()
  await act(async () => root.render(<TestRouter><CourseOfferingSettings cohort={cohort} courseDelivery="self_paced" onSaved={onSaved} onDraftChange={onDraftChange} onSalesChange={vi.fn()} offeringDirty /></TestRouter>))
  await waitForReadiness()
  expect(checkoutToggle()).toBeNull()
  expect(container.textContent).toContain('Save settings first. Then test and open sales here.')
  for (const [draft] of onDraftChange.mock.calls) expect(draft).not.toHaveProperty('public_checkout_enabled')
})

it('links the missing reply time to its field and keeps checkout off', async () => {
  api.getSetupReadiness.mockResolvedValue({ data: {
    readiness: { ...cohort.offering_readiness, catalog_copy: true, school_checkout_enabled: true, review_response_time_set: false },
    school_checkout: schoolCheckoutEnabled, errors: [],
  } })
  await render()
  await waitForReadiness()
  expect(container.querySelector('a[href$="#course-review-time"]')?.textContent).toContain('Needed: Typical response time for this course')
  expect(checkoutToggle()?.disabled).toBe(true)
})

it('checks readiness again once changed review settings are saved', async () => {
  const readinessWith = (review_response_time_set: boolean) => ({ data: {
    readiness: { ...cohort.offering_readiness, catalog_copy: true, school_checkout_enabled: true, review_response_time_set },
    school_checkout: schoolCheckoutEnabled, errors: [],
  } })
  const selling = { ...cohort, public_checkout_enabled: true, unlisted: true, public_slug: 'sample-course' }
  const show = (reviewChanged: boolean) => act(async () => root.render(
    <TestRouter><CourseOfferingSettings cohort={selling} reviewChanged={reviewChanged} onSaved={onSaved} /></TestRouter>,
  ))
  api.getSetupReadiness.mockResolvedValue(readinessWith(true))
  await show(true)
  await waitForReadiness()
  expect(container.textContent).not.toContain('New checkouts are paused')
  api.getSetupReadiness.mockResolvedValue(readinessWith(false))
  await show(false)
  await waitForReadiness()
  expect(container.textContent).toContain('New checkouts are paused')
  const link = [...container.querySelectorAll('a')].find(a => a.textContent === 'Open direct course link')
  expect(link?.getAttribute('href')).toBe('/courses/sample-course')
})

it('uses a separate confirmation to test, open or close sales', async () => {
  const onSalesChange = vi.fn()
  const sales = { test_student_email: null, revision: 0, blocked_reason: null }
  const testing = { ...sales, test_student_email: 'student@example.test', revision: 1 }
  api.getSetupReadiness.mockResolvedValue({ data: { readiness: { ...cohort.offering_readiness, catalog_copy: true, school_checkout_enabled: true }, school_checkout: schoolCheckoutEnabled, errors: [] } })
  const show = async (course_sales: NonNullable<CourseOfferingTerms['course_sales']>, enabled: boolean) =>
    act(async () => root.render(<TestRouter><CourseOfferingSettings cohort={{ ...cohort, public_checkout_enabled: enabled, course_sales }} onSaved={onSaved} onSalesChange={onSalesChange} /></TestRouter>))
  const click = (name: string) => act(async () => [...container.querySelectorAll('button')].find(button => button.textContent === name)!.click())
  await show(sales, false)
  await waitForReadiness()
  expect(container.textContent).toContain('Ready to test')
  const field = container.querySelector('input[type="email"]')!
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(field, testing.test_student_email)
    field.dispatchEvent(new Event('input', { bubbles: true }))
  })
  api.updateCohort.mockResolvedValue({ data: { cohort: { ...cohort, course_sales: testing, public_checkout_enabled: true } } })
  await click('Start test')
  expect(api.updateCohort).not.toHaveBeenCalled()
  await click('Confirm: Start test')
  expect(onSalesChange).toHaveBeenCalledWith(testing, true)
  await show(testing, true)
  await click('Open sales')
  expect(container.textContent).toContain('Anyone eligible')
  await click('Cancel')
  await click('Close sales')
  expect(container.textContent).toContain('Existing buyers keep access')
  await click('Confirm: Close sales')
  expect(api.updateCohort).toHaveBeenLastCalledWith(13, { public_checkout_enabled: false })
  await show({ ...testing, blocked_reason: 'Wait for payment.' }, true)
  expect(container.textContent).toContain('Wait for payment.')
  expect(container.textContent).not.toContain('Open sales')
  expect(container.textContent).toContain('Refresh sales')

  // Closed with a test purchase in progress: the same student can resume, and Close sales stays available.
  await show({ ...testing, blocked_reason: 'Wait for payment.' }, false)
  const buttons = () => [...container.querySelectorAll('button')].map(button => button.textContent)
  expect(buttons()).toContain('Resume test')
  expect(buttons()).toContain('Close sales')
  expect(buttons()).not.toContain('Remove test student')
  await click('Resume test')
  await click('Confirm: Resume test')
  expect(api.updateCohort).toHaveBeenLastCalledWith(13, expect.objectContaining({ test_student_email: 'student@example.test' }))
})

it('shows a non-blocking note in checkout readiness when no work is marked for review yet', async () => {
  api.getSetupReadiness.mockResolvedValue({
    data: {
      readiness: { ...cohort.offering_readiness, catalog_copy: true, school_checkout_enabled: true, review_response_time_set: true },
      course_review_work_marked: false,
      course_review_work_block: null,
      school_checkout: schoolCheckoutEnabled,
      errors: [],
    },
  })
  await render({ ...cohort, review_offer: 'project', instructor_response_target: 'within 5 Guam business days', course_review_work_marked: false })
  await waitForReadiness()
  expect(container.querySelector('[data-testid="readiness-missing-review-work"]')?.textContent)
    .toContain('Needed for lessons (does not block checkout)')
  expect(checkoutToggle()?.disabled).toBe(false)
})
