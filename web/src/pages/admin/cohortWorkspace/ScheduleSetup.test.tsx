// @vitest-environment jsdom

import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { ConfirmProvider } from '../../../contexts/ConfirmContext'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { ScheduleSetup } from './ScheduleSetup'

vi.mock('../../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ user: { id: 1, is_admin: true } }),
}))
vi.mock('../../../contexts/ToastContext', () => ({
  useToast: () => ({ success: vi.fn() }),
}))

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

type Setup = components['schemas']['CohortScheduleSetup']

const cohortId = 12
const joinLink = 'https://meet.example.test/session'
const draft: Setup['sessions'][number] = {
  id: 34,
  event_kind: 'live_class',
  title: 'Practice session',
  description: null,
  recurrence: 'once',
  starts_at: '2027-01-04T15:00:00Z',
  ends_at: '2027-01-04T16:00:00Z',
  activated_event_id: null,
}

let container: HTMLDivElement
let root: Root

beforeEach(() => {
  container = document.createElement('div')
  document.body.append(container)
  root = createRoot(container)
})

afterEach(async () => {
  await act(async () => root.unmount())
  container.remove()
  vi.restoreAllMocks()
})

async function mount(overrides: Partial<Setup> = {}) {
  vi.spyOn(api, 'getCohortScheduleSetup').mockResolvedValue({
    data: { time_zone: 'America/Chicago', sessions: [draft], meetings: null, ...overrides },
    error: null,
  })
  const onSessionActivated = vi.fn()
  const onMeetingsActivated = vi.fn()
  const onMeetingsPending = vi.fn()
  await act(async () => root.render(
    <MemoryRouter>
      <ConfirmProvider>
        <ScheduleSetup
          cohortId={cohortId}
          onSessionActivated={onSessionActivated}
          onMeetingsActivated={onMeetingsActivated}
          onMeetingsPending={onMeetingsPending}
        />
      </ConfirmProvider>
    </MemoryRouter>,
  ))
  return { onSessionActivated, onMeetingsActivated, onMeetingsPending }
}

function button(label: string, scope: ParentNode = container) {
  return [...scope.querySelectorAll('button')].find(element => element.textContent === label)!
}

async function fill(input: HTMLInputElement, value: string) {
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
}

async function verifyLink() {
  await act(async () => button('Set up session').click())
  await fill(container.querySelector<HTMLInputElement>('input[type="url"]')!, joinLink)
  await act(async () => container.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click())
}

it('clears verification when the join link changes', async () => {
  await mount()
  await verifyLink()

  const verified = container.querySelector<HTMLInputElement>('input[type="checkbox"]')!
  expect(verified.checked).toBe(true)
  expect(button('Activate session').disabled).toBe(false)

  const newLink = 'https://meet.example.test/replacement'
  await fill(container.querySelector<HTMLInputElement>('input[type="url"]')!, newLink)
  expect(container.querySelector('a')?.getAttribute('href')).toBe(newLink)
  expect(verified.checked).toBe(false)
  expect(button('Activate session').disabled).toBe(true)
})

it('blocks activation until both start and end times are supplied', async () => {
  const activate = vi.spyOn(api, 'activateCohortSetupSession').mockResolvedValue({
    data: { office_hour_id: 56 }, error: null,
  })
  const { onSessionActivated } = await mount({ sessions: [{ ...draft, starts_at: null, ends_at: null }] })
  await verifyLink()
  const [starts, ends] = container.querySelectorAll<HTMLInputElement>('input[type="datetime-local"]')
  await fill(starts, '2027-01-04T09:00')

  // Bypass the browser's required-field check to exercise the submit guard.
  await act(async () => container.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
  expect(container.querySelector('[role="alert"]')?.textContent).toContain('Enter a valid start and end time')
  expect(activate).not.toHaveBeenCalled()

  await fill(ends, '2027-01-04T10:00')
  await act(async () => button('Activate session').click())
  expect(activate).toHaveBeenCalledExactlyOnceWith(cohortId, draft.id, {
    meeting_url: joinLink,
    verified: true,
    starts_at: '2027-01-04T15:00:00.000Z',
    ends_at: '2027-01-04T16:00:00.000Z',
  })
  expect(onSessionActivated).toHaveBeenCalledOnce()
  expect(container.textContent).not.toContain(draft.title)
})

it('removes a draft only after confirmation', async () => {
  const discard = vi.spyOn(api, 'discardCohortSetupSession').mockResolvedValue({ data: null, error: null })
  await mount()

  await act(async () => button('Remove draft').click())
  const dialog = () => document.querySelector('[role="dialog"]')!
  expect(dialog().textContent).toContain('Remove this draft session?')
  expect(discard).not.toHaveBeenCalled()
  await act(async () => button('Cancel', dialog()).click())
  expect(discard).not.toHaveBeenCalled()
  expect(container.textContent).toContain(draft.title)

  await act(async () => button('Remove draft').click())
  await act(async () => button('Remove draft', dialog()).click())
  expect(discard).toHaveBeenCalledExactlyOnceWith(cohortId, draft.id)
  expect(container.textContent).not.toContain(draft.title)
})

it('activates Meetings with the selected host and clears the pending state', async () => {
  const instructorId = 78
  const configure = vi.spyOn(api, 'configurePrivateMeetings').mockResolvedValue({
    data: { config: { id: 90, cohort_id: cohortId, instructor_id: instructorId } },
    error: null,
  })
  const { onMeetingsActivated, onMeetingsPending } = await mount({
    sessions: [],
    meetings: {
      defaults: { timezone: 'America/Chicago' },
      eligible_hosts: [{ id: instructorId, name: 'Assigned instructor' }],
    },
  })

  expect(onMeetingsPending).toHaveBeenCalledExactlyOnceWith(true)
  expect(button('Activate Meetings').disabled).toBe(true)
  await act(async () => {
    const host = container.querySelector('select')!
    host.value = String(instructorId)
    host.dispatchEvent(new Event('change', { bubbles: true }))
  })
  await act(async () => button('Activate Meetings').click())

  expect(configure).toHaveBeenCalledExactlyOnceWith(cohortId, instructorId, true)
  expect(onMeetingsPending.mock.calls).toEqual([[true], [false]])
  expect(onMeetingsActivated).toHaveBeenCalledOnce()
  expect(container.textContent).not.toContain('Meetings setup')
})
