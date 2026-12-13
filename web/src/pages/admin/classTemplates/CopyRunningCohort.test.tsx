// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { CopyRunningCohort } from './CopyRunningCohort'

vi.mock('../../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ user: { is_admin: true }, schoolFeatures: { class_templates: true, cohort_emails: true } }),
}))

const source = { id: 3, name: 'Running cohort' }
const library: components['schemas']['ClassTemplateLibrary'] = {
  time_zone: 'America/Chicago',
  staff: [{ id: 8, name: 'Demo instructor', role: 'instructor' }],
  templates: [],
}
const clone: components['schemas']['AuthoringCloneResult']['clone'] = {
  id: 9, name: 'Copied draft', enrolled_count: 0,
  class_setup: {
    source: null, time_zone: library.time_zone,
    setup_needed: [{ key: 'chat:source_conflict:staff', label: 'Class chat: Teaching team' }],
    phases: [], sessions: [], meetings: null, attendance: {}, reminders: {},
    chat: {
      channels: [{ id: 101, name: 'Announcements', visibility: 'cohort', position: 0 }],
      issues: [{
        code: 'source_visibility_conflict', key: 'chat:source_conflict:staff', label: 'Teaching team',
        reason: 'Review the visibility of the teaching team conversation.',
      }],
    },
  },
}

let container: HTMLDivElement
let root: Root
const onClose = vi.fn()
const onCloned = vi.fn(async () => {})

beforeEach(() => {
  vi.clearAllMocks()
  vi.spyOn(api, 'getClassTemplates').mockResolvedValue({ data: library, error: null, status: 200 })
  vi.spyOn(api, 'cloneAuthoring').mockResolvedValue({ data: { clone, replayed: false }, error: null, status: 201 })
  container = document.createElement('div')
  document.body.append(container)
  root = createRoot(container)
})

afterEach(() => {
  act(() => root.unmount())
  container.remove()
  vi.restoreAllMocks()
})

const render = () => act(async () => root.render(
  <MemoryRouter><CopyRunningCohort source={source} onClose={onClose} onCloned={onCloned} /></MemoryRouter>,
))
const button = (label: string) => [...container.querySelectorAll('button')].find(element => element.textContent === label)!
const click = (element: HTMLElement) => act(async () => element.click())
const checkboxes = () => [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
const setStartDate = () => act(async () => {
  const date = container.querySelector('input[type="date"]')!
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(date, '2027-03-14')
  date.dispatchEvent(new Event('input', { bubbles: true }))
})

it('requires explicit confirmation and clears it when the staff selection changes', async () => {
  await render()
  const submit = button('Create draft cohort')
  const [staff, confirm] = checkboxes()
  const hint = container.querySelector('[role="status"]')
  await setStartDate()
  expect(container.querySelector<HTMLInputElement>('input[name="name"]')?.maxLength).toBe(120)
  expect(confirm.required).toBe(true)
  expect(confirm.labels?.[0]?.textContent).toContain('Confirm staff will be assigned later')
  expect(confirm.labels?.[0]?.textContent).toContain('Required')
  expect(hint?.textContent).toBe('Confirm you’ll assign staff later to continue.')
  expect(submit.getAttribute('aria-describedby')).toBe(hint?.id)
  expect(submit.disabled).toBe(true)
  await click(submit)
  expect(api.cloneAuthoring).not.toHaveBeenCalled()

  await click(confirm)
  expect(submit.disabled).toBe(false)
  expect(hint?.textContent).toBe('')
  expect(submit.hasAttribute('aria-describedby')).toBe(false)
  await click(staff)
  expect(confirm.checked).toBe(false)
  expect(confirm.labels?.[0]?.textContent).toContain('Confirm selected staff')
  expect(hint?.textContent).toBe('Confirm the selected staff to continue.')
  expect(submit.getAttribute('aria-describedby')).toBe(hint?.id)
  expect(submit.disabled).toBe(true)
  await click(confirm)
  await click(submit)
  expect(api.cloneAuthoring).toHaveBeenCalledWith('cohorts', source.id, expect.objectContaining({
    start_date: '2027-03-14', staff_ids: [8], staff_confirmed: true,
  }))
})

it('recovers from submission errors, reuses a retry ID, and gives changed inputs a new ID', async () => {
  const copy = vi.mocked(api.cloneAuthoring)
  copy.mockRejectedValueOnce(new Error('Request interrupted'))
    .mockResolvedValueOnce({ data: null, error: 'Choose another cohort name.', status: 422 })
  await render()
  await setStartDate()
  await click(checkboxes()[1])
  const submit = button('Create draft cohort')
  await click(submit)
  expect(container.querySelector('[role="alert"]')?.textContent).toBe('Could not copy the cohort. Try again.')
  expect(submit.disabled).toBe(false)

  await click(submit)
  expect(container.querySelector('[role="alert"]')?.textContent).toBe('Choose another cohort name.')
  const options = copy.mock.calls[0][2]
  expect(options.client_request_id).toBeTruthy()
  expect(copy.mock.calls[1][2]).toEqual(options)
  container.querySelector<HTMLInputElement>('input[name="name"]')!.value = 'Updated draft'
  await click(submit)
  expect(copy.mock.calls[2][2].name).toBe('Updated draft')
  expect(copy.mock.calls[2][2].client_request_id).not.toBe(options.client_request_id)
  expect(container.querySelector('[role="alert"]')).toBeNull()
  expect(button('Open cohort')).toBeDefined()
})

it('recovers from a staff load error and opens a draft with chat issues and no template source', async () => {
  vi.mocked(api.getClassTemplates).mockResolvedValueOnce({ data: null, error: 'Staff temporarily unavailable.', status: 503 })
  await render()
  expect(container.querySelector('[role="alert"]')?.textContent).toBe('Staff temporarily unavailable.')
  await click(button('Retry'))
  await setStartDate()
  await click(checkboxes()[1])
  await click(button('Create draft cohort'))

  expect(api.cloneAuthoring).toHaveBeenCalledWith('cohorts', source.id, expect.objectContaining({
    staff_ids: [], staff_confirmed: true,
  }))
  expect(document.activeElement?.textContent).toBe('Copied draft starts with an empty roster and checkout off.')
  expect(container.textContent).toContain('Class chat needs review')
  expect(container.textContent).toContain('Review the visibility of the teaching team conversation.')
  expect(container.textContent).not.toContain('version')
  await click(button('Open cohort'))
  expect(onCloned).toHaveBeenCalledWith(clone)
})

const emailLibrary = { ...library, email: { templates: [], roles: {} } } as components['schemas']['ClassTemplateLibrary']

it('says before and after copying that the cohort’s own email edits are not copied', async () => {
  vi.mocked(api.getClassTemplates).mockResolvedValue({ data: emailLibrary, error: null, status: 200 })
  vi.mocked(api.cloneAuthoring).mockResolvedValue({
    data: { clone: { ...clone, class_setup: { ...clone.class_setup!, email: { emails: 2 } } }, replayed: false }, error: null, status: 201,
  })
  await render()
  expect(container.textContent).toContain('The draft can inherit the source’s saved class template email defaults or, for an ordinary cohort, the school defaults.')
  await setStartDate()
  await click(checkboxes()[1])
  await click(button('Create draft cohort'))
  expect(container.textContent).toContain('2 emails from the template, saved as a draft.')
  expect(container.textContent).toContain('The copied cohort’s own email edits weren’t copied.')
  expect(container.textContent).not.toContain('No emails were copied')
})

it('explains school-default inheritance and links to email review after copying an ordinary cohort', async () => {
  vi.mocked(api.getClassTemplates).mockResolvedValue({ data: emailLibrary, error: null, status: 200 })
  await render()
  await setStartDate()
  await click(checkboxes()[1])
  await click(button('Create draft cohort'))
  expect(container.textContent).toContain('An ordinary cohort can inherit the school’s default emails.')
  expect(container.textContent).not.toContain('No emails were copied')
  const review = [...container.querySelectorAll('a')].find(link => link.textContent === 'Review cohort email')
  expect(review?.getAttribute('href')).toBe('/admin/cohorts/9?tab=communication')
})

it('says nothing about email when cohort email is off for the school', async () => {
  await render()
  expect(container.textContent).not.toContain('Cohort email')
  await setStartDate()
  await click(checkboxes()[1])
  await click(button('Create draft cohort'))
  expect(container.textContent).not.toContain('Cohort email')
})
