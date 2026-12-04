// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { CurriculumSummary } from '../../../types/api'
import type { components } from '../../../types/api.generated'
import { ClassTemplateLibrary } from './ClassTemplateLibrary'

const confirmMock = vi.fn(async () => true)
vi.mock('../../../contexts/ConfirmContext', () => ({
  useConfirm: () => confirmMock,
}))
vi.mock('../../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ user: { is_admin: true }, schoolFeatures: { class_templates: true } }),
}))

const template: components['schemas']['ClassTemplate'] = {
  id: 3, template_key: 'foundations', version: 1, name: 'Foundations template', curriculum_id: 1,
  defaults: {
    course_delivery: 'program', require_end_date: false, end: null,
    date_inputs: [], modules: [], phases: [], roles: [], chat: [], sessions: [], meetings: null,
    attendance: {}, reminders: {}, checklist: [],
  },
}

const curriculum: CurriculumSummary = {
  id: 1, name: 'Foundations', description: null, total_weeks: null, status: 'active',
  grading_scale: 'letter_abc_redo', updated_at: '2026-12-04', modules_count: 1,
  archive_blocked: false, live_checkout_offerings: [], active_self_paced_learners: false,
}

let container: HTMLDivElement
let root: Root

beforeEach(() => {
  vi.clearAllMocks()
  confirmMock.mockResolvedValue(true)
  container = document.createElement('div')
  document.body.append(container)
  root = createRoot(container)
})

afterEach(() => {
  act(() => root.unmount())
  container.remove()
  vi.restoreAllMocks()
})

const renderLibrary = () => act(async () => root.render(
  <MemoryRouter><ClassTemplateLibrary /></MemoryRouter>,
))
const button = (label: string) => [...container.querySelectorAll('button')].find(element => element.textContent === label)!

it('renders an initial LoadError with Retry when the library fails to load', async () => {
  const getTemplates = vi.spyOn(api, 'getClassTemplates')
    .mockResolvedValueOnce({ data: null, error: 'Templates service offline', status: 503 })
    .mockResolvedValueOnce({ data: { time_zone: 'America/Chicago', staff: [], templates: [template] }, error: null, status: 200 })
  vi.spyOn(api, 'getCurricula').mockResolvedValue({ data: { curricula: [curriculum] }, error: null, status: 200 })

  await renderLibrary()
  expect(container.textContent).toContain('Could not load this view.')
  expect(container.textContent).toContain('Templates service offline')

  await act(async () => button('Retry').click())
  expect(getTemplates).toHaveBeenCalledTimes(2)
  expect(container.textContent).toContain('Foundations template')
})

it('shows a stale-data LoadError with Retry when a refresh fails after data is already loaded', async () => {
  const getTemplates = vi.spyOn(api, 'getClassTemplates')
    .mockResolvedValueOnce({ data: { time_zone: 'America/Chicago', staff: [], templates: [template] }, error: null, status: 200 })
    .mockResolvedValueOnce({ data: null, error: 'Refresh timed out', status: 504 })
    .mockResolvedValueOnce({ data: { time_zone: 'America/Chicago', staff: [], templates: [] }, error: null, status: 200 })
  vi.spyOn(api, 'getCurricula').mockResolvedValue({ data: { curricula: [curriculum] }, error: null, status: 200 })
  vi.spyOn(api, 'archiveClassTemplate').mockResolvedValue({ data: null, error: null, status: 204 })

  await renderLibrary()
  expect(container.textContent).toContain('Foundations template')

  await act(async () => button('Archive').click())
  expect(container.textContent).toContain('Foundations template')
  expect(container.textContent).toContain('Saved data may be out of date.')
  expect(container.textContent).toContain('Refresh timed out')

  await act(async () => button('Retry').click())
  expect(getTemplates).toHaveBeenCalledTimes(3)
  expect(container.textContent).not.toContain('Saved data may be out of date.')
  expect(container.textContent).toContain('There are no class templates yet.')
})
