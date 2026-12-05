// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { CurriculumResponse } from '../../../types/api'
import type { components } from '../../../types/api.generated'
import { ClassTemplateEditor } from './ClassTemplateEditor'

vi.mock('../../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ user: { is_admin: true }, schoolFeatures: { class_templates: true } }),
}))

function LocationProbe() {
  const location = useLocation()
  return <output data-testid="location">{`${location.pathname}${location.search}`}</output>
}

const curriculum: CurriculumResponse['curriculum'] = {
  id: 1, name: 'Foundations', description: null, total_weeks: null, status: 'active',
  grading_scale: 'letter_abc_redo', updated_at: '2026-12-04', modules_count: 1,
  archive_blocked: false, live_checkout_offerings: [], active_self_paced_learners: false,
  modules: [{
    id: 2, curriculum_id: 1, name: 'Practice', module_type: 'live_class', description: null,
    position: 0, total_days: null, day_offset: 0, schedule_days: 'tth', updated_at: '2026-12-04',
    scheduled_day_names: ['Tuesday', 'Thursday'], week_count: 1, lessons_count: 0,
    archived_lessons_count: 0, lessons: [], submissions_count: 0, deletion_blocked: false,
  }],
}
const template: components['schemas']['ClassTemplate'] = {
  id: 3, template_key: 'foundations', version: 1, name: 'Foundations template', curriculum_id: 1,
  defaults: {
    course_delivery: 'program', require_end_date: false, end: { anchor: 'start_date', offset_days: 0 },
    date_inputs: [], modules: [], phases: [], roles: [], chat: [], sessions: [], meetings: null,
    attendance: {}, reminders: {},
  },
}

let container: HTMLDivElement
let root: Root
const onSaved = vi.fn()

beforeEach(async () => {
  onSaved.mockClear()
  vi.spyOn(api, 'getCurriculum').mockResolvedValue({ data: { curriculum }, error: null, status: 200 })
  vi.spyOn(api, 'saveClassTemplate').mockResolvedValue({ data: { template }, error: null, status: 201 })
  container = document.createElement('div')
  document.body.append(container)
  root = createRoot(container)
  await act(async () => root.render(
    <MemoryRouter initialEntries={['/admin/settings?tab=class-templates']}>
      <LocationProbe />
      <ClassTemplateEditor template={template} curricula={[curriculum]} onClose={vi.fn()} onSaved={onSaved} />
    </MemoryRouter>,
  ))
})

afterEach(() => {
  act(() => root.unmount())
  container.remove()
  vi.restoreAllMocks()
})

const button = (label: string) => [...container.querySelectorAll('button')].find(element => element.textContent === label)!
const setInput = (input: HTMLInputElement, value: string) => act(async () => {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
  input.dispatchEvent(new Event('input', { bubbles: true }))
})

it('keeps attendance and reminders editable without a template checklist', async () => {
  const section = [...container.querySelectorAll('details')].find(element =>
    element.querySelector('summary')?.textContent === 'Attendance and reminders',
  )!
  section.open = true
  const threshold = section.querySelector<HTMLInputElement>('input[type="number"]')!
  await setInput(threshold, '4')
  await act(async () => section.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click())
  expect(container.textContent).not.toContain('Checklist item')

  await act(async () => button('Save new version').click())
  const [payload] = vi.mocked(api.saveClassTemplate).mock.calls[0]
  expect(payload.defaults).not.toHaveProperty('checklist')
  expect(payload.defaults).toMatchObject({
    attendance: { attendance_absence_threshold: 4 },
    reminders: { learner_nudges: true },
  })
})

it('opens the section containing an invalid field and keeps the template unsaved', async () => {
  expect(container.textContent).toContain('Practice · Tue/Thu')
  expect(container.textContent).toContain('Staff and class chat')
  await act(async () => button('Add draft session').click())
  const title = [...container.querySelectorAll('label')].find(label => label.textContent === 'Session title')!
  const section = title.closest('details')!
  expect(section.open).toBe(false)
  await act(async () => button('Save new version').click())
  expect(section.open).toBe(true)
  expect(title.querySelector('input')?.validity.valueMissing).toBe(true)
  expect(api.saveClassTemplate).not.toHaveBeenCalled()
  expect(onSaved).not.toHaveBeenCalled()
})

it('accepts a negative day offset after an incomplete number entry', async () => {
  const offset = container.querySelector<HTMLInputElement>('input[type="number"][min="-3650"]')!
  offset.closest('details')!.open = true
  await setInput(offset, '-')
  expect(offset.value).toBe('')
  expect(offset.validity.valueMissing).toBe(true)

  await setInput(offset, '-2')
  await act(async () => button('Save new version').click())
  expect(api.saveClassTemplate).toHaveBeenCalledWith(expect.objectContaining({
    defaults: expect.objectContaining({ end: { anchor: 'start_date', offset_days: -2 } }),
  }), template.id)
  expect(onSaved).toHaveBeenCalledOnce()
})

it('warns when duplicate Class chat conversation names are entered', async () => {
  await act(async () => button('Add chat definition').click())
  await act(async () => button('Add chat definition').click())
  const labelInputs = [...container.querySelectorAll<HTMLInputElement>('fieldset legend')]
    .filter(legend => legend.textContent === 'Chat definition')
    .map(legend => legend.parentElement!.querySelector<HTMLInputElement>('input')!)
  expect(labelInputs).toHaveLength(2)

  await setInput(labelInputs[0], 'Announcements')
  await setInput(labelInputs[1], 'announcements')
  expect(container.textContent).toContain('Duplicate conversation name: Announcements')
})

it('renders module names as RecordLinks outside the checkbox label and guards unsaved edits on click', async () => {
  const moduleLink = container.querySelector<HTMLAnchorElement>('a[data-record-link="module"]')!
  expect(moduleLink.textContent).toBe('Practice')
  expect(moduleLink.getAttribute('href')).toBe('/admin/modules/2?return_to=%2Fadmin%2Fsettings%3Ftab%3Dclass-templates')
  expect(moduleLink.closest('label')).toBeNull()

  const checkbox = container.querySelector<HTMLInputElement>('input[type="checkbox"][aria-label="Include Practice"]')!
  expect(checkbox.checked).toBe(false)
  await act(async () => checkbox.click())
  expect(checkbox.checked).toBe(true)

  // Editor is now dirty; clicking the module link must prompt before leaving.
  const activeDialogTitles = () => [...document.body.querySelectorAll('[role="dialog"] h2')].map(el => el.textContent)
  const activeDialogButton = (label: string) =>
    [...document.body.querySelectorAll<HTMLButtonElement>('[role="dialog"] button')].find(el => el.textContent === label)!

  await act(async () => moduleLink.click())
  expect(activeDialogTitles()).toContain('Leave without saving?')
  expect(container.querySelector('[data-testid="location"]')?.textContent).toBe('/admin/settings?tab=class-templates')

  await act(async () => activeDialogButton('Keep editing').click())
  expect(activeDialogTitles()).not.toContain('Leave without saving?')
  expect(container.querySelector('[data-testid="location"]')?.textContent).toBe('/admin/settings?tab=class-templates')

  await act(async () => moduleLink.click())
  expect(activeDialogTitles()).toContain('Leave without saving?')
  await act(async () => activeDialogButton('Discard changes and leave').click())
  expect(container.querySelector('[data-testid="location"]')?.textContent).toBe('/admin/modules/2?return_to=%2Fadmin%2Fsettings%3Ftab%3Dclass-templates')
})
