// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { CourseCatalogRoute } from './CourseCatalogRoute'

const state = vi.hoisted(() => ({
  userId: 'user_a' as string | null,
  auth: { isSignedIn: true, isLoading: false, user: { id: 1 } as unknown, enrollments: [], sessionError: null, sessionErrorCode: null, schoolSlug: null, syncSession: vi.fn() },
  getCourseOffering: vi.fn(), getCourseOfferings: vi.fn(), getPendingCoursePurchases: vi.fn(), getCourseCheckoutStatus: vi.fn(), startCourseCheckout: vi.fn(),
}))
vi.mock('@clerk/clerk-react', () => ({ useAuth: () => ({ userId: state.userId }) }))
vi.mock('../contexts/AuthContext', () => ({ useAuthContext: () => state.auth }))
vi.mock('../lib/api', () => ({ api: state }))
let root: Root, container: HTMLDivElement
const offering = { id: 13, name: 'Python', slug: 'course-python', lesson_count: 1, syllabus: [], curriculum_name: 'Foundations', checkout_available: true, price_cents: 14900, access_months: 12, instructor_message_weeks: 6 }
const assign = vi.fn()

beforeEach(() => {
  vi.clearAllMocks()
  vi.stubGlobal('location', { ...window.location, assign })
  state.userId = 'user_a'; state.auth.user = { id: 1 }
  state.getCourseOffering.mockResolvedValue({ data: { offering } })
  state.getPendingCoursePurchases.mockResolvedValue({ data: { purchases: [] } })
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
})
afterEach(() => { act(() => root.unmount()); container.remove(); vi.unstubAllGlobals() })

const render = (url: string) => act(async () => root.render(
  <MemoryRouter initialEntries={[url]}><Routes><Route path="/courses/:slug" element={<CourseCatalogRoute />} /></Routes></MemoryRouter>,
))
const button = (name: string) => [...container.querySelectorAll('button')].find(entry => entry.textContent?.includes(name))!

it.each([
  ['starting', '/courses/course-python', 'Continue to secure checkout'],
  ['resuming', '/courses/course-python?checkout=return&purchase_id=20&offering_id=13', 'Continue checkout'],
])('never sends the next account to a checkout the last one was %s', async (_name, url, label) => {
  state.getCourseCheckoutStatus.mockResolvedValue({ data: { status: 'failed', purchase_id: 20, cohort: { id: 13, name: 'Python' }, can_continue: true } })
  let answer: (value: unknown) => void = () => {}
  state.startCourseCheckout.mockReturnValue(new Promise(resolve => { answer = resolve }))
  await render(url)
  await act(async () => button(label).click())
  expect(state.startCourseCheckout).toHaveBeenCalledOnce()

  state.userId = 'user_b'; state.auth.user = { id: 2 }
  await render(url)
  await act(async () => answer({ data: { url: 'https://checkout.example.test/first-account' } }))

  expect(assign).not.toHaveBeenCalled()
  expect(button(label).disabled).toBe(false)
})

it('still opens checkout for the account that started it', async () => {
  state.startCourseCheckout.mockResolvedValue({ data: { url: 'https://checkout.example.test/own' } })
  await render('/courses/course-python')
  await act(async () => button('Continue to secure checkout').click())
  expect(assign).toHaveBeenCalledWith('https://checkout.example.test/own')
})
