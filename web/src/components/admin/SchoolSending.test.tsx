// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { SchoolSending } from './SchoolSending'
import { api } from '../../lib/api'
import type { SchoolSending as SchoolSendingState, SchoolSendHold } from '../../types/api'

const mocks = vi.hoisted(() => ({ confirm: vi.fn(), success: vi.fn(), error: vi.fn() }))
vi.mock('../../lib/api', () => ({ api: { getSchoolSending: vi.fn(), releaseSchoolSendHold: vi.fn() } }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => mocks.confirm }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: mocks.success, error: mocks.error }) }))
;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const hold = (overrides: Partial<SchoolSendHold> = {}): SchoolSendHold => ({
  id: 7, reason: 'complaint_rate', reason_label: 'too many recipients marked the school\'s email as spam',
  message: 'Sending is paused for this school because too many recipients marked the school\'s email as spam. A school admin can review and release the pause in School settings, Sending.',
  created_at: '2026-12-01T10:00:00Z', released_at: null, released_by_name: null, release_note: null, ...overrides,
})
const state = (overrides: Partial<SchoolSendingState> = {}): SchoolSendingState => ({
  enforced: true,
  hold: null,
  budgets: [
    { channel: 'email', used: 120, limit: 5000 },
    { channel: 'push', used: 49_000, limit: 50_000 },
    { channel: 'announcements', used: 2, limit: 100 },
  ],
  failures: [
    { channel: 'email', count: 0, threshold: 10 },
    { channel: 'push', count: 6, threshold: 5 },
    { channel: 'message_fanout', count: 0, threshold: 3 },
    { channel: 'scheduled_task', count: 0, threshold: 1 },
    { channel: 'github', count: 0, threshold: 5 },
  ],
  recent_holds: [],
  recent_alerts: [],
  ...overrides,
})

let root: Root
let container: HTMLDivElement
beforeEach(() => { container = document.createElement('div'); document.body.append(container); root = createRoot(container) })
afterEach(() => { act(() => root.unmount()); container.remove(); vi.resetAllMocks() })

const tick = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })
async function render(sending: SchoolSendingState) {
  vi.mocked(api.getSchoolSending).mockResolvedValue({ data: { school_sending: sending } } as never)
  await act(async () => root.render(<SchoolSending />))
  await tick()
}
const button = (label: string) => Array.from(container.querySelectorAll('button')).find((item) => item.textContent?.trim() === label) as HTMLButtonElement | undefined

it('shows normal sending with today\'s usage and flags a channel over its failure threshold', async () => {
  await render(state())

  expect(container.textContent).toContain('Sending normally')
  expect(container.textContent).toContain('120 of 5,000')
  expect(container.textContent).toContain('49,000 of 50,000')
  expect(container.textContent).toContain('6 failed')
  expect(button('Resume sending')).toBeUndefined()
  expect(container.textContent).not.toContain('not enforced')
})

it('explains shadow mode for a school whose limits are not enforced', async () => {
  await render(state({ enforced: false }))
  expect(container.textContent).toContain('Limits are not enforced for this school yet')
  expect(container.textContent).toContain('Sending normally')
})

it('a pause while limits are not enforced says sends continue, and can still be cleared', async () => {
  const retained = hold({ reason: 'email_budget', reason_label: 'the school reached its daily email limit' })
  await render(state({ enforced: false, hold: retained, recent_holds: [retained] }))
  expect(container.textContent).toContain('This school has a pause (the school reached its daily email limit) that isn\u2019t enforced yet, so sends continue.')
  expect(container.textContent).not.toContain('Sending is paused')
  expect(container.textContent).not.toContain('Sending normally')
  expect(container.textContent).toContain('sends are counted against them, but none are refused')

  mocks.confirm.mockResolvedValue(true)
  vi.mocked(api.releaseSchoolSendHold).mockResolvedValue({ data: { school_sending: state({ enforced: false }) } } as never)
  await act(async () => button('Resume sending')!.click())
  await tick()
  expect(mocks.confirm).toHaveBeenCalledWith(expect.objectContaining({ description: expect.stringContaining('This clears the pause.') }))
  expect(api.releaseSchoolSendHold).toHaveBeenCalledWith(7, '')
  expect(container.textContent).toContain('Sending normally')
})

it('an enforced pause says sending is paused', async () => {
  await render(state({ enforced: true, hold: hold() }))
  expect(container.textContent).toContain('Sending is paused')
  expect(container.textContent).not.toContain('Pause not enforced')
  expect(container.textContent).not.toContain('Limits are not enforced')
})

it('shows the pause reason and resumes sending with a note after confirming', async () => {
  const paused = hold()
  await render(state({ hold: paused, recent_holds: [paused] }))
  expect(container.textContent).toContain('Sending is paused')
  expect(container.textContent).toContain('marked the school\'s email as spam')

  const textarea = container.querySelector('textarea')!
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(textarea, ' Bounced list cleaned ')
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
  })
  mocks.confirm.mockResolvedValue(true)
  const released = hold({ released_at: '2026-12-01T11:00:00Z', released_by_name: 'Ada Admin', release_note: 'Bounced list cleaned' })
  vi.mocked(api.releaseSchoolSendHold).mockResolvedValue({ data: { school_sending: state({ recent_holds: [released] }) } } as never)

  await act(async () => button('Resume sending')!.click())
  await tick()

  expect(api.releaseSchoolSendHold).toHaveBeenCalledWith(7, 'Bounced list cleaned')
  expect(mocks.success).toHaveBeenCalledWith('Sending resumed.')
  expect(container.textContent).toContain('Sending normally')
  expect(container.textContent).toContain('by Ada Admin')
  expect(container.textContent).toContain('Resumed')
})

it('keeps the pause when the admin cancels, and reports a failed release', async () => {
  await render(state({ hold: hold() }))
  mocks.confirm.mockResolvedValue(false)
  await act(async () => button('Resume sending')!.click())
  expect(api.releaseSchoolSendHold).not.toHaveBeenCalled()

  mocks.confirm.mockResolvedValue(true)
  vi.mocked(api.releaseSchoolSendHold).mockResolvedValue({ error: 'Sending is not paused for this school' } as never)
  await act(async () => button('Resume sending')!.click())
  await tick()
  expect(mocks.error).toHaveBeenCalledWith('Sending is not paused for this school')
  expect(container.textContent).toContain('Sending is paused')
})

it('reloads the current state when the pause changed in another tab (409)', async () => {
  await render(state({ hold: hold() }))
  mocks.confirm.mockResolvedValue(true)
  vi.mocked(api.releaseSchoolSendHold).mockResolvedValue({ data: null, error: 'This pause has changed since you opened it.', status: 409 } as never)
  const newer = hold({ id: 9, reason: 'push_budget', reason_label: 'the school reached its daily push notification limit', message: 'Sending is paused for this school because the school reached its daily push notification limit.' })
  vi.mocked(api.getSchoolSending).mockResolvedValue({ data: { school_sending: state({ hold: newer, recent_holds: [newer] }) } } as never)

  await act(async () => button('Resume sending')!.click())
  await tick()

  expect(api.releaseSchoolSendHold).toHaveBeenCalledWith(7, '')
  expect(mocks.error).toHaveBeenCalledWith('This pause has changed since you opened it.')
  expect(api.getSchoolSending).toHaveBeenCalledTimes(2)
  expect(container.textContent).toContain('daily push notification limit')
})

it('offers a retry when the status cannot load', async () => {
  vi.mocked(api.getSchoolSending).mockResolvedValueOnce({ error: 'Network down' } as never)
  await act(async () => root.render(<SchoolSending />))
  await tick()
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('Network down')

  vi.mocked(api.getSchoolSending).mockResolvedValueOnce({ data: { school_sending: state() } } as never)
  await act(async () => button('Try again')!.click())
  await tick()
  expect(container.textContent).toContain('Sending normally')
})
