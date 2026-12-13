// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { CohortManagement } from '../CohortManagement'
import { CreateClassTemplateCohort } from './CreateClassTemplateCohort'

const { refreshCohorts } = vi.hoisted(() => ({ refreshCohorts: vi.fn(async () => {}) }))
vi.mock('../../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ user: { is_admin: true }, schoolFeatures: { class_templates: true } }),
}))
vi.mock('../../../contexts/CohortContext', () => ({ useCohortContext: () => ({ refreshCohorts }) }))
vi.mock('../../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn(), error: vi.fn() }) }))

const library: components['schemas']['ClassTemplateLibrary'] = {
  time_zone: 'America/Chicago',
  staff: [{ id: 8, name: 'Demo instructor', role: 'instructor' }],
  templates: [{
    id: 3, template_key: 'foundations', version: 2, name: 'Foundations template', curriculum_id: 1,
    defaults: {
      course_delivery: 'program', require_end_date: false, end: null,
      date_inputs: [{ key: 'orientation', label: 'Orientation', required: true }],
      roles: [{ key: 'teacher', label: 'Lead instructor', required: true }],
      modules: [], phases: [], chat: [], sessions: [], meetings: null, attendance: {}, reminders: {},
    },
  }],
}
const clone: components['schemas']['AuthoringCloneResult']['clone'] = {
  id: 9, name: 'Demo cohort', enrolled_count: 0,
  class_setup: {
    source: { template_key: 'foundations', version: 2, name: 'Foundations template' },
    time_zone: library.time_zone,
    setup_needed: [{ key: 'date:orientation', label: 'Orientation date' }],
    phases: [], sessions: [], meetings: null, attendance: {}, reminders: {},
    chat: {
      channels: [
        { id: 101, name: 'Announcements', visibility: 'cohort', position: 0 },
        { id: 102, name: 'Teaching team', visibility: 'staff_only', position: 1 },
      ],
      issues: [],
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
  vi.spyOn(api, 'createCohortFromTemplate').mockResolvedValue({ data: { clone, replayed: false }, error: null, status: 201 })
  container = document.createElement('div')
  document.body.append(container)
  root = createRoot(container)
})

afterEach(() => {
  act(() => root.unmount())
  container.remove()
  vi.restoreAllMocks()
})

const button = (label: string) => [...container.querySelectorAll('button')].find(element => element.textContent === label)!
const setDatesAndName = () => {
  container.querySelector<HTMLInputElement>('input[name="name"]')!.value = clone.name
  container.querySelector<HTMLInputElement>('input[name="start_date"]')!.value = '2027-03-14'
}
const renderDialog = () => act(async () => root.render(
  <MemoryRouter><CreateClassTemplateCohort onClose={onClose} onCloned={onCloned} /></MemoryRouter>,
))

it('requires a name and start date, then requires confirmation for selected staff', async () => {
  await renderDialog()
  const submit = button('Create draft cohort')
  await act(async () => submit.click())
  expect(api.createCohortFromTemplate).not.toHaveBeenCalled()

  setDatesAndName()
  const staff = [...container.querySelectorAll('select')].find(element => element.options[0].textContent === 'Assign later')!
  await act(async () => {
    staff.value = '8'
    staff.dispatchEvent(new Event('change', { bubbles: true }))
  })
  expect(submit.disabled).toBe(true)
  await act(async () => container.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click())
  await act(async () => submit.click())
  expect(api.createCohortFromTemplate).toHaveBeenCalledWith(3, expect.objectContaining({
    dates: {}, staff: { teacher: 8 }, staff_confirmed: true,
  }))
})

it('focuses the create confirmation, shows remaining setup and can open the draft', async () => {
  await renderDialog()
  expect(container.textContent).toContain('Central Time (CT)')
  setDatesAndName()
  await act(async () => button('Create draft cohort').click())

  expect(container.querySelector('h2')?.textContent).toBe('Draft cohort created')
  expect(document.activeElement?.textContent).toBe('Demo cohort starts with an empty roster.')
  expect(container.querySelector('h3')?.textContent).toBe('Still needed')
  expect(container.querySelector('li')?.textContent).toBe('Orientation date')
  const channelLinks = [...container.querySelectorAll<HTMLAnchorElement>('a[data-record-link="channel"]')]
  expect(channelLinks.map(link => [
    link.textContent,
    link.getAttribute('href'),
    link.closest('li')?.querySelector('span')?.textContent,
  ])).toEqual([
    ['Announcements', '/admin/channels/101?return_to=%2F', 'Learners and staff'],
    ['Teaching team', '/admin/channels/102?return_to=%2F', 'Staff only'],
  ])
  expect(channelLinks.every(link => link.className.includes('min-h-11'))).toBe(true)
  expect(onClose).not.toHaveBeenCalled()
  await act(async () => button('Open cohort').click())
  expect(onCloned).toHaveBeenCalledWith(clone)
})

it('shows missing Class chat defaults in both preview and confirmation for review', async () => {
  const missingLibrary: components['schemas']['ClassTemplateLibrary'] = {
    ...library,
    templates: [{
      ...library.templates[0],
      defaults: { ...library.templates[0].defaults, chat: [] },
    }],
  }
  const missingClone: components['schemas']['AuthoringCloneResult']['clone'] = {
    ...clone,
    class_setup: {
      ...clone.class_setup!,
      setup_needed: [{ key: 'chat:missing', label: 'Class chat conversations' }],
      chat: {
        channels: [],
        issues: [{
          code: 'missing_defaults',
          key: 'chat:missing',
          label: 'Class chat conversations',
          reason: 'No Class chat conversations are configured on this template.',
        }],
      },
    },
  }
  vi.spyOn(api, 'getClassTemplates').mockResolvedValue({ data: missingLibrary, error: null, status: 200 })
  vi.spyOn(api, 'createCohortFromTemplate').mockResolvedValue({ data: { clone: missingClone, replayed: false }, error: null, status: 201 })

  await renderDialog()
  expect(container.textContent).toContain('No Class chat conversations are configured on this template. Missing defaults will be flagged for review.')

  setDatesAndName()
  await act(async () => button('Create draft cohort').click())
  expect(container.textContent).toContain('Class chat needs review')
  expect(container.textContent).toContain('No Class chat conversations are configured on this template.')
  expect(container.querySelectorAll('a[data-record-link="channel"]')).toHaveLength(0)
})

it('shows conflicting Class chat defaults in both preview and confirmation for review', async () => {
  const conflictingLibrary: components['schemas']['ClassTemplateLibrary'] = {
    ...library,
    templates: [{
      ...library.templates[0],
      defaults: {
        ...library.templates[0].defaults,
        chat: [
          { key: 'team-a', label: 'Team', visibility: 'cohort' },
          { key: 'team-b', label: 'Team', visibility: 'staff' },
        ],
      },
    }],
  }
  const conflictClone: components['schemas']['AuthoringCloneResult']['clone'] = {
    ...clone,
    class_setup: {
      ...clone.class_setup!,
      setup_needed: [{ key: 'chat:conflict:team-a', label: 'Class chat: Team' }],
      chat: {
        channels: [],
        issues: [{
          code: 'duplicate_name_visibility_conflict',
          key: 'chat:conflict:team-a',
          label: 'Team',
          reason: 'Multiple conversations are configured as "Team" with conflicting visibility settings.',
        }],
      },
    },
  }
  vi.spyOn(api, 'getClassTemplates').mockResolvedValue({ data: conflictingLibrary, error: null, status: 200 })
  vi.spyOn(api, 'createCohortFromTemplate').mockResolvedValue({ data: { clone: conflictClone, replayed: false }, error: null, status: 201 })

  await renderDialog()
  expect(container.textContent).toContain('conflicting visibility settings and will be flagged for review')

  setDatesAndName()
  await act(async () => button('Create draft cohort').click())
  expect(container.textContent).toContain('Class chat needs review')
  expect(container.textContent).toContain('Multiple conversations are configured as "Team" with conflicting visibility settings.')
})

it('says the cohort email from the template is an unapproved draft and links to it', async () => {
  const emailClone = { ...clone, class_setup: { ...clone.class_setup!, email: { emails: 2 } } }
  vi.spyOn(api, 'createCohortFromTemplate').mockResolvedValue({ data: { clone: emailClone, replayed: false }, error: null, status: 201 })

  await renderDialog()
  setDatesAndName()
  await act(async () => button('Create draft cohort').click())
  expect(container.textContent).toContain('Cohort email · 2 emails from the template, saved as a draft.')
  expect(container.textContent).toContain('Choose signers and approve the schedule before anything is sent.')
  const link = container.querySelector<HTMLAnchorElement>('a[href="/admin/cohorts/9?tab=communication"]')
  expect(link?.textContent).toBe('Review cohort email')
  expect(link?.className).toContain('min-h-11')
})

it('leaves cohort email out of the confirmation when the summary has none', async () => {
  await renderDialog()
  setDatesAndName()
  await act(async () => button('Create draft cohort').click())
  expect(container.textContent).not.toContain('Cohort email')
})

it('shows the self-paced peer-space review issue linked to cohort settings', async () => {
  const selfPacedLibrary: components['schemas']['ClassTemplateLibrary'] = {
    ...library,
    templates: [{
      ...library.templates[0],
      defaults: {
        ...library.templates[0].defaults,
        course_delivery: 'self_paced',
        chat: [{ key: 'announcements', label: 'Announcements', visibility: 'cohort' }],
      },
    }],
  }
  const selfPacedClone: components['schemas']['AuthoringCloneResult']['clone'] = {
    ...clone,
    class_setup: {
      ...clone.class_setup!,
      setup_needed: [{ key: 'chat:self_paced_peer_space', label: 'Class chat: Course community (self-paced)' }],
      chat: {
        channels: [{ id: 101, name: 'Announcements', visibility: 'cohort', position: 0 }],
        issues: [{
          code: 'self_paced_peer_space_disabled',
          key: 'chat:self_paced_peer_space',
          label: 'Course community (self-paced)',
          reason: "Learners can't see Class chat until peer space is turned on for this self-paced cohort.",
        }],
      },
    },
  }
  vi.spyOn(api, 'getClassTemplates').mockResolvedValue({ data: selfPacedLibrary, error: null, status: 200 })
  vi.spyOn(api, 'createCohortFromTemplate').mockResolvedValue({ data: { clone: selfPacedClone, replayed: false }, error: null, status: 201 })

  await renderDialog()
  expect(container.textContent).toContain("Learners can't see Class chat until peer space is turned on in cohort settings for this self-paced cohort.")

  setDatesAndName()
  await act(async () => button('Create draft cohort').click())
  expect(container.textContent).toContain("Learners can't see Class chat until peer space is turned on for this self-paced cohort.")
  const settingsLink = container.querySelector<HTMLAnchorElement>('a[href="/admin/cohorts/9?tab=settings"]')
  expect(settingsLink?.textContent).toBe('Open cohort settings')
  expect(settingsLink?.className).toContain('min-h-11')
})

it('suppresses the self-paced peer-space preview warning when no learner conversation survives conflict resolution', async () => {
  const conflictingOnlySelfPaced: components['schemas']['ClassTemplateLibrary'] = {
    ...library,
    templates: [
      {
        ...library.templates[0],
        id: 3,
        name: 'Conflicting self-paced',
        defaults: {
          ...library.templates[0].defaults,
          course_delivery: 'self_paced',
          chat: [
            { key: 'team-learner', label: 'Team', visibility: 'cohort' },
            { key: 'team-staff', label: 'Team', visibility: 'staff' },
          ],
        },
      },
      {
        ...library.templates[0],
        id: 4,
        name: 'Mixed self-paced',
        defaults: {
          ...library.templates[0].defaults,
          course_delivery: 'self_paced',
          chat: [
            { key: 'team-learner', label: 'Team', visibility: 'cohort' },
            { key: 'team-staff', label: 'Team', visibility: 'staff' },
            { key: 'announcements', label: 'Announcements', visibility: 'cohort' },
          ],
        },
      },
    ],
  }
  vi.spyOn(api, 'getClassTemplates').mockResolvedValue({ data: conflictingOnlySelfPaced, error: null, status: 200 })

  await renderDialog()
  expect(container.textContent).toContain('Multiple conversations are configured as "Team" with conflicting visibility settings and will be flagged for review.')
  expect(container.textContent).not.toContain("Learners can't see Class chat until peer space is turned on")

  const templateSelect = container.querySelector<HTMLSelectElement>('select')!
  await act(async () => {
    templateSelect.value = '4'
    templateSelect.dispatchEvent(new Event('change', { bubbles: true }))
  })
  expect(container.textContent).toContain('Multiple conversations are configured as "Team" with conflicting visibility settings and will be flagged for review.')
  expect(container.textContent).toContain("Learners can't see Class chat until peer space is turned on in cohort settings for this self-paced cohort.")
})

it('reuses the per-template client_request_id across template switches and form remounts', async () => {
  const twoTemplateLibrary: components['schemas']['ClassTemplateLibrary'] = {
    ...library,
    templates: [
      library.templates[0],
      { ...library.templates[0], id: 4, template_key: 'advanced', name: 'Advanced template' },
    ],
  }
  vi.spyOn(api, 'getClassTemplates').mockResolvedValue({ data: twoTemplateLibrary, error: null, status: 200 })
  const createMock = vi.spyOn(api, 'createCohortFromTemplate')
    .mockResolvedValueOnce({ data: null, error: 'Connection lost', status: 0 })
    .mockResolvedValueOnce({ data: { clone, replayed: true }, error: null, status: 200 })

  await renderDialog()
  setDatesAndName()
  await act(async () => button('Create draft cohort').click())
  expect(container.textContent).toContain('Connection lost')
  expect(createMock).toHaveBeenCalledTimes(1)
  const firstRequestId = createMock.mock.calls[0][1].client_request_id

  // Switch away and back to remount TemplateCohortForm.
  const templateSelect = container.querySelector<HTMLSelectElement>('select')!
  await act(async () => {
    templateSelect.value = '4'
    templateSelect.dispatchEvent(new Event('change', { bubbles: true }))
  })
  await act(async () => {
    templateSelect.value = '3'
    templateSelect.dispatchEvent(new Event('change', { bubbles: true }))
  })

  setDatesAndName()
  await act(async () => button('Create draft cohort').click())
  expect(createMock).toHaveBeenCalledTimes(2)
  expect(createMock.mock.calls[1][1].client_request_id).toBe(firstRequestId)
  expect(container.querySelector('h2')?.textContent).toBe('Draft cohort created')
})

it.each(['close button', 'Escape', 'backdrop'])('refreshes the cohorts list after dismissing the confirmation with %s', async route => {
  const getCohorts = vi.spyOn(api, 'getCohorts').mockResolvedValue({ data: { cohorts: [] }, error: null, status: 200 })
  vi.spyOn(api, 'getCurricula').mockResolvedValue({ data: { curricula: [] }, error: null, status: 200 })
  await act(async () => root.render(<MemoryRouter><CohortManagement /></MemoryRouter>))
  await act(async () => button('New cohort').click())
  await act(async () => button('Start from a class template').click())
  expect(container.querySelector('[role="dialog"] h2')?.textContent).toBe('Start from a class template')
  expect(container.querySelector('select')?.selectedOptions[0]?.textContent).toBe('Foundations template · v2')
  setDatesAndName()
  await act(async () => button('Create draft cohort').click())
  expect(getCohorts).toHaveBeenCalledOnce()

  await act(async () => {
    if (route === 'close button') {
      container.querySelector<HTMLButtonElement>('button[aria-label="Close Draft cohort created"]')!.click()
    } else if (route === 'Escape') {
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    } else {
      container.querySelector<HTMLDivElement>('[data-state="open"]')!.click()
    }
  })
  expect(container.querySelector('[role="dialog"]')).toBeNull()
  expect(getCohorts).toHaveBeenCalledTimes(2)
  expect(refreshCohorts).toHaveBeenCalledOnce()
})
