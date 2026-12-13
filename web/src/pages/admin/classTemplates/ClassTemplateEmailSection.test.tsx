// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { CurriculumResponse } from '../../../types/api'
import type { components } from '../../../types/api.generated'
import { ClassTemplateEditor } from './ClassTemplateEditor'
import { entryKeyFor, type EmailOptions } from './ClassTemplateEmailSection'

vi.mock('../../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ user: { is_admin: true }, schoolFeatures: { class_templates: true, cohort_emails: true } }),
}))

type Template = components['schemas']['ClassTemplate']

const moduleRow = (id: number, name: string, position: number) => ({
  id, curriculum_id: 1, name, module_type: 'live_class' as const, description: null,
  position, total_days: 5, day_offset: position * 7, schedule_days: 'weekdays', updated_at: '2026-12-04',
  scheduled_day_names: ['Monday'], week_count: 1, lessons_count: 0,
  archived_lessons_count: 0, lessons: [], submissions_count: 0, deletion_blocked: false,
})
const curriculum: CurriculumResponse['curriculum'] = {
  id: 1, name: 'Bootcamp', description: null, total_weeks: null, status: 'active',
  grading_scale: 'letter_abc_redo', updated_at: '2026-12-04', modules_count: 2,
  archive_blocked: false, live_checkout_offerings: [], active_self_paced_learners: false,
  modules: [moduleRow(2, 'Prework', 0), moduleRow(3, 'Live', 1)],
}
const options: EmailOptions = {
  roles: { lead_instructor: { label: 'Lead instructor', title: 'Instructor' }, school: { label: 'School' } },
  templates: [
    { id: 11, template_key: 'prework-welcome', version: 2, name: 'Prework welcome', selectable: true, signer_role_key: 'school',
      trigger: { kind: 'date_offset', anchor: 'phase_start', phase_key: 'prework', offset_days: 0 }, variants: [] },
    { id: 12, template_key: 'live-kickoff', version: 1, name: 'Live kickoff', selectable: true, signer_role_key: 'lead_instructor',
      trigger: { kind: 'date_offset', anchor: 'phase_start', phase_key: 'live', offset_days: -1 },
      variants: [{ key: 'not-started', progress_filter: 'not_started', enabled: true }] },
    { id: 13, template_key: 'purchase-checkin', version: 1, name: 'Purchase check-in', selectable: true, signer_role_key: 'school',
      trigger: { kind: 'personal_start', event: 'purchase_fulfillment', offset_days: 3 }, variants: [] },
  ],
}
const baseDefaults: Template['defaults'] = {
  course_delivery: 'program', require_end_date: false, end: null, date_inputs: [],
  modules: [
    { module_id: 2, name: 'Prework', assigned: true, release_pattern: 'weekdays', start: null, day_offset: 0 },
    { module_id: 3, name: 'Live', assigned: true, release_pattern: 'weekdays', start: null, day_offset: 7 },
  ],
  phases: [], roles: [], chat: [], sessions: [], meetings: null, attendance: {}, reminders: {},
}
const stored = {
  sequence: [{ key: 'prework', template_key: 'prework-welcome', template_version_id: 11, variant_overrides: {} }],
  phase_bindings: { prework: { label: 'Prework', start_anchor: { kind: 'cohort_start' as const }, end_anchor: { kind: 'module_end' as const, module_id: 2 } } },
  roles: {},
}

let container: HTMLDivElement
let root: Root

beforeEach(() => {
  vi.spyOn(api, 'getCurriculum').mockResolvedValue({ data: { curriculum }, error: null, status: 200 })
  vi.spyOn(api, 'saveClassTemplate').mockImplementation(async data => ({ data: { template: { id: 3, template_key: 'bootcamp', version: 2, name: data.name, curriculum_id: 1, defaults: data.defaults } }, error: null, status: 201 }))
  container = document.createElement('div')
  document.body.append(container)
  root = createRoot(container)
})

afterEach(() => {
  act(() => root.unmount())
  container.remove()
  vi.restoreAllMocks()
})

async function renderEditor(defaults: Template['defaults'], email?: EmailOptions) {
  const template: Template = { id: 3, template_key: 'bootcamp', version: 1, name: 'Bootcamp template', curriculum_id: 1, defaults }
  await act(async () => root.render(
    <MemoryRouter>
      <ClassTemplateEditor template={template} curricula={[curriculum]} email={email} onClose={vi.fn()} onSaved={vi.fn()} />
    </MemoryRouter>,
  ))
}

const section = () => [...container.querySelectorAll('details')].find(element => element.querySelector('summary')?.textContent === 'Cohort email')
const button = (label: string, scope: ParentNode = container) => [...scope.querySelectorAll('button')].find(element => element.textContent === label || element.getAttribute('aria-label') === label)!
const field = (label: string, scope: ParentNode = container) => [...scope.querySelectorAll('label')].find(element => element.firstChild?.textContent === label)!
  .querySelector<HTMLInputElement | HTMLSelectElement>('input, select')!
const choose = (select: HTMLSelectElement, value: string) => act(async () => {
  select.value = value
  select.dispatchEvent(new Event('change', { bubbles: true }))
})
const type = (input: HTMLInputElement, value: string) => act(async () => {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
  input.dispatchEvent(new Event('input', { bubbles: true }))
})
const save = async () => {
  await act(async () => button('Save new version').click())
  return vi.mocked(api.saveClassTemplate).mock.calls[0][0].defaults
}

it('selects and orders email versions with live phases and sender titles', async () => {
  await renderEditor({ ...baseDefaults, cohort_email: stored }, options)
  const email = section()!
  email.open = true
  expect(email.textContent).toContain('start with these emails as a draft')
  expect(email.textContent).toContain('On Prework start')
  expect(email.textContent).toContain('Email phases')
  expect(email.textContent).not.toContain('Self-paced timing')

  await choose(field('Email to add', email) as HTMLSelectElement, '12')
  await act(async () => button('Add email', email).click())
  expect(email.textContent).toContain('1 day before live start')
  expect(email.textContent).toContain('Selected emails also use live')
  await act(async () => button('Move email 2 up', email).click())
  await act(async () => email.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click())

  await type(field('New phase name', email) as HTMLInputElement, 'Live')
  await act(async () => button('Add phase', email).click())
  expect(email.textContent).toContain('1 day before Live start')
  expect(email.textContent).not.toContain('Selected emails also use')
  const live = [...email.querySelectorAll('fieldset')].find(element => element.querySelector('legend')?.textContent === 'Live')!
  await choose(field('Start date', live) as HTMLSelectElement, 'module_start')
  await choose(field('Start date module', live) as HTMLSelectElement, '3')

  await type(field('Title on emails', email) as HTMLInputElement, 'Bootcamp lead')

  const defaults = await save()
  expect(defaults.cohort_email).toEqual({
    sequence: [
      { key: 'live-kickoff', template_key: 'live-kickoff', template_version_id: 12, variant_overrides: { 'not-started': false } },
      stored.sequence[0],
    ],
    phase_bindings: {
      ...stored.phase_bindings,
      live: { label: 'Live', start_anchor: { kind: 'module_start', module_id: 3 }, end_anchor: null },
    },
    roles: { lead_instructor: { label: 'Lead instructor', title: 'Bootcamp lead' } },
  })
})

it('keeps entry keys distinct after replacing an email and adding the original again', async () => {
  await renderEditor({ ...baseDefaults, cohort_email: { ...stored, sequence: [] } }, options)
  const email = section()!
  email.open = true

  await choose(field('Email to add', email) as HTMLSelectElement, '11')
  await act(async () => button('Add email', email).click())
  await choose(email.querySelector<HTMLSelectElement>('ol li select')!, '12')
  await choose(field('Email to add', email) as HTMLSelectElement, '11')
  await act(async () => button('Add email', email).click())

  const defaults = await save()
  expect(defaults.cohort_email?.sequence.map(entry => [entry.key, entry.template_key])).toEqual([
    ['live-kickoff', 'live-kickoff'],
    ['prework-welcome', 'prework-welcome'],
  ])
})

it('suffixes an entry key that another entry already uses', () => {
  const sequence = [{ key: 'checkin', template_key: 'kickoff', template_version_id: 1, variant_overrides: {} }]
  expect(entryKeyFor('checkin', sequence)).toBe('checkin-2')
  expect(entryKeyFor('checkin', sequence, 0)).toBe('checkin')
  expect(entryKeyFor('kickoff', sequence)).toBe('kickoff')
})

it('shows purchase-start timing for a self-paced template and keeps live phases', async () => {
  await renderEditor({ ...baseDefaults, course_delivery: 'self_paced', cohort_email: stored }, options)
  const email = section()!
  email.open = true
  await choose(field('Email to add', email) as HTMLSelectElement, '13')
  await act(async () => button('Add email', email).click())

  expect(email.textContent).toContain('Self-paced timing')
  expect(email.textContent).toContain('Cohort dates and phases apply only to emails that use them.')
  expect(email.textContent).toContain('3 days after each learner’s purchase')
  expect(email.textContent).toContain('Prework welcome uses cohort dates')
  expect(email.textContent).toContain('1 phase saved for live delivery stays with the template')
  expect(email.textContent).not.toContain('Email phases')

  const defaults = await save()
  expect(defaults.cohort_email?.phase_bindings).toEqual(stored.phase_bindings)
  expect(defaults.cohort_email?.sequence.map(entry => entry.template_version_id)).toEqual([11, 13])
})

it('repairs excluded module selections in saved live phases without leaving self-paced delivery', async () => {
  const unrelatedPhase = { label: 'Live', start_anchor: { kind: 'module_start' as const, module_id: 3 } }
  await renderEditor({
    ...baseDefaults,
    course_delivery: 'self_paced',
    cohort_email: {
      ...stored,
      phase_bindings: {
        prework: { ...stored.phase_bindings.prework, progress_module_ids: [2, 3] },
        live: unrelatedPhase,
      },
    },
  }, options)
  const email = section()!
  email.open = true
  expect(button('Clear unavailable module selections', email)).toBeUndefined()
  await act(async () => container.querySelector<HTMLInputElement>('[aria-label="Include Prework"]')!.click())
  expect(email.textContent).toContain('Saved live phases reference modules that this template no longer includes.')
  expect(email.textContent).not.toContain('Email phases')
  await act(async () => button('Clear unavailable module selections', email).click())
  expect(button('Clear unavailable module selections', email)).toBeUndefined()

  const defaults = await save()
  expect(defaults.course_delivery).toBe('self_paced')
  expect(defaults.modules.find(module => module.module_id === 2)?.assigned).toBe(false)
  expect(defaults.cohort_email?.phase_bindings).toEqual({
    prework: { ...stored.phase_bindings.prework, end_anchor: null, progress_module_ids: [3] },
    live: unrelatedPhase,
  })
})

it('hides the section while cohort email is off and passes saved email defaults through', async () => {
  await renderEditor({ ...baseDefaults, cohort_email: stored })
  expect(section()).toBeUndefined()
  const defaults = await save()
  expect(defaults.cohort_email).toEqual(stored)
})

it('shows and removes unavailable progress modules without deleting the phase', async () => {
  const excludedDefaults: Template['defaults'] = {
    ...baseDefaults,
    modules: [
      baseDefaults.modules[0],
      { ...baseDefaults.modules[1], assigned: false },
    ],
    cohort_email: {
      ...stored,
      phase_bindings: {
        prework: { ...stored.phase_bindings.prework, progress_module_ids: [2, 3] },
      },
    },
  }
  await renderEditor(excludedDefaults, options)
  const email = section()!
  email.open = true

  expect(email.textContent).toContain('1 selected module is not included in this template.')
  await act(async () => button('Remove unavailable modules', email).click())
  expect(email.textContent).not.toContain('not included in this template')
  expect(email.textContent).toContain('Prework')

  const defaults = await save()
  expect(defaults.cohort_email?.phase_bindings.prework.progress_module_ids).toEqual([2])
})

it('preserves a distinct role label override when clearing its title', async () => {
  const customLabelDefaults: Template['defaults'] = {
    ...baseDefaults,
    cohort_email: {
      ...stored,
      roles: { lead_instructor: { label: 'Bootcamp lead', title: 'Lead' } },
    },
  }
  await renderEditor(customLabelDefaults, options)
  const email = section()!
  email.open = true

  await type(field('Title on emails', email) as HTMLInputElement, '')
  const savedWithLabel = await save()
  expect(savedWithLabel.cohort_email?.roles).toEqual({
    lead_instructor: { label: 'Bootcamp lead' },
  })
})

it('removes the role override when clearing its title and no distinct label override remains', async () => {
  const schoolLabelDefaults: Template['defaults'] = {
    ...baseDefaults,
    cohort_email: {
      ...stored,
      roles: { lead_instructor: { label: 'Lead instructor', title: 'Lead' } },
    },
  }
  await renderEditor(schoolLabelDefaults, options)
  const email = section()!
  email.open = true

  await type(field('Title on emails', email) as HTMLInputElement, '')
  const savedCleared = await save()
  expect(savedCleared.cohort_email?.roles).toEqual({})
})

it('clears and disables Email to add when the chosen email is used to replace an existing row', async () => {
  await renderEditor({ ...baseDefaults, cohort_email: stored }, options)
  const email = section()!
  email.open = true

  const addSelect = field('Email to add', email) as HTMLSelectElement
  const addButton = button('Add email', email) as HTMLButtonElement
  await choose(addSelect, '12')
  expect(addSelect.value).toBe('12')
  expect(addButton.disabled).toBe(false)

  // Replace row 1 (Prework welcome) with Live kickoff (12) while 12 is still selected in Email to add.
  await choose(email.querySelector<HTMLSelectElement>('ol li select')!, '12')
  expect(addSelect.value).toBe('')
  expect(addButton.disabled).toBe(true)

  // Clicking Add email must not append a duplicate Live kickoff slot.
  await act(async () => addButton.click())
  const defaults = await save()
  expect(defaults.cohort_email?.sequence.map(entry => [entry.key, entry.template_key, entry.template_version_id])).toEqual([
    ['live-kickoff', 'live-kickoff', 12],
  ])
})

it.each([false, true])('only treats an explicitly saved constructor phase as available (%s)', async saved => {
  const constructorOptions: EmailOptions = {
    ...options,
    templates: options.templates.map(option => option.id === 11
      ? { ...option, trigger: { ...option.trigger, phase_key: 'constructor' } }
      : option),
  }
  const phaseBindings: NonNullable<Template['defaults']['cohort_email']>['phase_bindings'] = {
    prework: {
      label: 'Prework',
      start_anchor: { kind: 'offset', relative_to: 'phase_start', phase_key: 'constructor', days: 0 },
    },
    ...(saved ? { constructor: { label: 'Orientation', start_anchor: { kind: 'cohort_start' as const } } } : {}),
  }
  await renderEditor({ ...baseDefaults, cohort_email: { ...stored, phase_bindings: phaseBindings } }, constructorOptions)
  const email = section()!
  email.open = true

  expect(email.textContent?.includes('Selected emails also use constructor')).toBe(!saved)
  const reference = field('Reference phase', email) as HTMLSelectElement
  expect(reference.selectedOptions[0].textContent).toBe(saved ? 'Orientation' : 'Phase unavailable')
})

it.each([false, true])('restores curriculum-specific selections when switching back (initial load failed: %s)', async initialLoadFailed => {
  const secondCurriculum: CurriculumResponse['curriculum'] = {
    ...curriculum,
    id: 2,
    name: 'Web Dev',
    modules: [{ ...moduleRow(20, 'Intro', 0), curriculum_id: 2 }],
  }
  if (initialLoadFailed) {
    vi.mocked(api.getCurriculum).mockResolvedValueOnce({ data: null, error: 'Curriculum unavailable.', status: 503 })
  }
  vi.mocked(api.getCurriculum).mockImplementation(async id => ({
    data: { curriculum: id === 2 ? secondCurriculum : curriculum },
    error: null,
    status: 200,
  }))
  const richPhases: NonNullable<Template['defaults']['cohort_email']>['phase_bindings'] = {
    orientation: {
      label: 'Orientation',
      start_anchor: { kind: 'cohort_start' },
      end_anchor: { kind: 'offset', relative_to: 'phase_start', phase_key: 'prework', days: 2 },
    },
    prework: {
      label: 'Prework',
      start_anchor: { kind: 'module_start', module_id: 2 },
      end_anchor: { kind: 'module_end', module_id: 3 },
      progress_module_ids: [2, 3],
    },
  }
  const initialModules: Template['defaults']['modules'] = [
    { module_id: 2, name: 'Prework', assigned: true, release_pattern: 'weekdays', start: { anchor: 'start_date', offset_days: 1 }, day_offset: 0 },
    { module_id: 3, name: 'Live', assigned: true, release_pattern: 'weekdays', start: null, day_offset: 7 },
  ]
  const initialPhases: Template['defaults']['phases'] = [
    { key: 'prework', label: 'Prework', start: { anchor: 'start_date', offset_days: 0 }, end: null, module_ids: [2, 3] },
  ]
  const template: Template = {
    id: 3, template_key: 'bootcamp', version: 1, name: 'Bootcamp template', curriculum_id: 1,
    defaults: { ...baseDefaults, modules: initialModules, phases: initialPhases, cohort_email: { ...stored, phase_bindings: richPhases } },
  }
  await act(async () => root.render(
    <MemoryRouter>
      <ClassTemplateEditor template={template} curricula={[curriculum, secondCurriculum]} email={options} onClose={vi.fn()} onSaved={vi.fn()} />
    </MemoryRouter>,
  ))

  const curriculumSelect = container.querySelector<HTMLSelectElement>('select[required]')!
  await choose(curriculumSelect, '2')

  const email = section()!
  email.open = true
  // Labels, cohort-relative anchors, and phase chains stay intact; only stale module references are cleared.
  expect(email.textContent).toContain('Orientation')
  expect(email.textContent).toContain('Prework')

  // Make a safe non-module edit while on curriculum B.
  await type(field('Title on emails', email) as HTMLInputElement, 'Program lead')

  const savedOnSecond = await save()
  expect(savedOnSecond.modules.map(mod => [mod.module_id, mod.assigned])).toEqual([[20, true]])
  expect(savedOnSecond.phases).toEqual([{ ...initialPhases[0], module_ids: [] }])
  expect(savedOnSecond.cohort_email?.roles).toEqual({ lead_instructor: { label: 'Lead instructor', title: 'Program lead' } })
  expect(savedOnSecond.cohort_email?.phase_bindings).toEqual({
    orientation: richPhases.orientation,
    prework: {
      label: 'Prework',
      start_anchor: { kind: 'module_start', module_id: null },
      end_anchor: { kind: 'module_end', module_id: null },
      progress_module_ids: [],
    },
  })

  // Switching back to the original curriculum restores module assignment/schedule defaults,
  // generic phase module selections, and email phase module/progress IDs while retaining non-module edits.
  vi.mocked(api.saveClassTemplate).mockClear()
  await choose(curriculumSelect, '1')
  expect(email.textContent).not.toContain('Module unavailable')
  expect(email.textContent).not.toContain('not included in this template')
  const savedBackOnFirst = await save()
  expect(savedBackOnFirst.modules).toEqual(initialModules)
  expect(savedBackOnFirst.phases).toEqual(initialPhases)
  expect(savedBackOnFirst.cohort_email?.phase_bindings).toEqual(richPhases)
  expect(savedBackOnFirst.cohort_email?.roles).toEqual({ lead_instructor: { label: 'Lead instructor', title: 'Program lead' } })
})

it('does not restore ordinary phase modules after deleting and reusing the setup key', async () => {
  const secondCurriculum: CurriculumResponse['curriculum'] = {
    ...curriculum, id: 2, name: 'Web Dev', modules: [{ ...moduleRow(20, 'Intro', 0), curriculum_id: 2 }],
  }
  vi.mocked(api.getCurriculum).mockImplementation(async id => ({
    data: { curriculum: id === 2 ? secondCurriculum : curriculum }, error: null, status: 200,
  }))
  const template: Template = {
    id: 3, template_key: 'bootcamp', version: 1, name: 'Bootcamp template', curriculum_id: 1,
    defaults: { ...baseDefaults, phases: [
      { key: 'orientation', label: 'Original orientation', start: null, end: null, module_ids: [2] },
      { key: 'live', label: 'Live', start: null, end: null, module_ids: [3] },
    ] },
  }
  await act(async () => root.render(
    <MemoryRouter>
      <ClassTemplateEditor template={template} curricula={[curriculum, secondCurriculum]} onClose={vi.fn()} onSaved={vi.fn()} />
    </MemoryRouter>,
  ))

  const curriculumSelect = container.querySelector<HTMLSelectElement>('select[required]')!
  await choose(curriculumSelect, '2')
  await act(async () => button('Remove phase').click())
  await act(async () => button('Add phase').click())
  const phases = [...container.querySelectorAll('fieldset')].filter(el => el.firstElementChild?.textContent === 'Phase')
  const replacement = phases.at(-1)!
  await type(field('Label', replacement) as HTMLInputElement, 'New orientation')
  await type(field('Setup key', replacement) as HTMLInputElement, 'orientation')
  await choose(curriculumSelect, '1')

  const saved = await save()
  expect(saved.phases.map(({ key, label, module_ids }) => [key, label, module_ids])).toEqual([
    ['live', 'Live', [3]], ['orientation', 'New orientation', []],
  ])
})

it('does not restore deleted phase module bindings when a phase with the same key is recreated before switching back', async () => {
  const secondCurriculum: CurriculumResponse['curriculum'] = {
    ...curriculum,
    id: 2,
    name: 'Web Dev',
    modules: [{ ...moduleRow(20, 'Intro', 0), curriculum_id: 2 }],
  }
  vi.mocked(api.getCurriculum).mockImplementation(async id => ({
    data: { curriculum: id === 2 ? secondCurriculum : curriculum },
    error: null,
    status: 200,
  }))
  const initialEmailPhases: NonNullable<Template['defaults']['cohort_email']>['phase_bindings'] = {
    orientation: {
      label: 'Orientation',
      start_anchor: { kind: 'module_start', module_id: 2 },
      end_anchor: null,
      progress_module_ids: [2],
    },
    prework: {
      label: 'Prework',
      start_anchor: { kind: 'module_start', module_id: 2 },
      end_anchor: { kind: 'module_end', module_id: 3 },
      progress_module_ids: [2, 3],
    },
  }
  const template: Template = {
    id: 3, template_key: 'bootcamp', version: 1, name: 'Bootcamp template', curriculum_id: 1,
    defaults: { ...baseDefaults, cohort_email: { ...stored, phase_bindings: initialEmailPhases } },
  }
  await act(async () => root.render(
    <MemoryRouter>
      <ClassTemplateEditor template={template} curricula={[curriculum, secondCurriculum]} email={options} onClose={vi.fn()} onSaved={vi.fn()} />
    </MemoryRouter>,
  ))

  const curriculumSelect = container.querySelector<HTMLSelectElement>('select[required]')!
  await choose(curriculumSelect, '2')

  const email = section()!
  email.open = true
  const orientationFieldset = [...email.querySelectorAll('fieldset')].find(element => element.querySelector('legend')?.textContent === 'Orientation')!
  await act(async () => button('Remove phase', orientationFieldset).click())

  await type(field('New phase name', email) as HTMLInputElement, 'Orientation')
  await act(async () => button('Add phase', email).click())
  const recreated = [...email.querySelectorAll('fieldset')].find(element => element.querySelector('legend')?.textContent === 'Orientation')!
  await choose(field('Start date', recreated) as HTMLSelectElement, 'module_start')

  await choose(curriculumSelect, '1')
  const saved = await save()
  expect(saved.cohort_email?.phase_bindings).toEqual({
    prework: initialEmailPhases.prework,
    orientation: {
      label: 'Orientation',
      start_anchor: { kind: 'module_start', module_id: null },
      end_anchor: null,
    },
  })
})

it.each([false, true])('uses own-key lookups for variant overrides even when a variant key is constructor (enabled: %s)', async enabled => {
  const variantOptions: EmailOptions = {
    ...options,
    templates: options.templates.map(option => option.id === 12
      ? { ...option, variants: [{ key: 'constructor', progress_filter: 'not_started', enabled }] }
      : option),
  }
  await renderEditor({
    ...baseDefaults,
    cohort_email: {
      ...stored,
      sequence: [{ key: 'kickoff', template_key: 'live-kickoff', template_version_id: 12, variant_overrides: {} }],
    },
  }, variantOptions)
  const email = section()!
  email.open = true

  const checkbox = email.querySelector<HTMLInputElement>('ol input[type="checkbox"]')!
  expect(checkbox.checked).toBe(enabled)
  await act(async () => checkbox.click())
  const saved = await save()
  expect(saved.cohort_email?.sequence[0].variant_overrides).toEqual({ constructor: !enabled })
})

it.each([false, true])('uses own-key lookups for sender roles named constructor (school defines role: %s)', async schoolDefines => {
  const roleOptions: EmailOptions = {
    ...options,
    roles: schoolDefines
      ? { ...options.roles, constructor: { label: 'School constructor', title: 'School title' } }
      : options.roles,
  }
  await renderEditor({
    ...baseDefaults,
    cohort_email: {
      ...stored,
      roles: schoolDefines ? {} : { constructor: { label: 'Course constructor', title: 'Lead builder' } },
    },
  }, roleOptions)
  const email = section()!
  email.open = true

  const roleNameLabel = [...email.querySelectorAll('label')].find(element => element.firstChild?.textContent === 'Role name')
  if (schoolDefines) {
    expect(roleNameLabel).toBeUndefined()
    expect(email.textContent).toContain('School constructor')
    const titleInput = email.querySelector<HTMLInputElement>('input[aria-label="Title on emails for School constructor"]')!
    expect(titleInput.value).toBe('')
    expect(titleInput.placeholder).toBe('School title')
  } else {
    expect(roleNameLabel).toBeDefined()
    const input = roleNameLabel!.querySelector<HTMLInputElement>('input')!
    expect(input.value).toBe('Course constructor')
    await type(input, 'Program constructor')
    const saved = await save()
    expect(saved.cohort_email?.roles.constructor).toEqual({ label: 'Program constructor', title: 'Lead builder' })
  }
})
