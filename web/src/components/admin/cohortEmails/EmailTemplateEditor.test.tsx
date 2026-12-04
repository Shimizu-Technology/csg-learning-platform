// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { EmailTemplateEditor } from './EmailTemplateEditor'
import { SchoolEmailAuthoringDefaults } from './SchoolEmailAuthoringDefaults'
import { initialTemplate, type SchoolDefaults, type TemplateVersion } from './templateAuthoring'

const api = vi.hoisted(() => ({
  saveCohortEmailSettings: vi.fn(),
  saveCohortEmailTemplate: vi.fn(),
  validateCohortEmailTemplate: vi.fn(),
}))
vi.mock('../../../lib/api', () => ({ api }))

const defaults: SchoolDefaults = {
  roles: { school: { label: 'School' }, lead_instructor: { label: 'Lead instructor' }, mentor: { label: 'Mentor' } },
  field_alias_bindings: { instructor_name: 'mentor' },
}
const warning = {
  path: 'rules.trigger.event', code: 'first_open_access_help',
  message: 'Learners who never open the course will not receive this check-in from the first course open trigger.',
}
const version: TemplateVersion = {
  ...initialTemplate(), id: 10, template_key: 'welcome', version: 1,
  name: 'Welcome', subject: 'Hello', body: 'Welcome to class.',
  cohort_id: null, archived_at: null, created_at: '2026-12-04T01:00:00Z', validation_errors: [], warnings: [],
}

let host: HTMLDivElement
let root: Root
beforeEach(() => {
  vi.useFakeTimers()
  vi.resetAllMocks()
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})
afterEach(() => {
  act(() => root.unmount())
  host.remove()
  vi.useRealTimers()
})

function select(label: string, value: string) {
  const field = [...host.querySelectorAll('label')].find(item => item.firstElementChild?.textContent === label)
  const control = field?.querySelector('select')
  expect(control).toBeDefined()
  act(() => {
    control!.value = value
    control!.dispatchEvent(new Event('change', { bubbles: true }))
  })
  return control!
}

it('shows live copy and structure errors together and updates warnings with the response', async () => {
  api.validateCohortEmailTemplate
    .mockResolvedValueOnce({ data: { validation_errors: [
      { path: 'rules', code: 'invalid_structure', message: 'Progress scope is invalid.' },
      { path: 'body', code: 'unknown_field', message: 'Unknown field {missing}.' },
    ], warnings: [warning] } })
    .mockResolvedValueOnce({ data: { validation_errors: [
      { path: 'rules', code: 'invalid_structure', message: 'Progress scope is invalid.' },
    ], warnings: [] } })
  const onSaved = vi.fn()
  await act(async () => root.render(<EmailTemplateEditor version={{ ...version, body: 'Hello {missing}.' }}
    fields={[]} roles={defaults.roles} onSaved={onSaved} onClose={vi.fn()} />))
  select('Progress scope', 'phase')
  await act(async () => vi.advanceTimersByTimeAsync(400))
  expect(api.validateCohortEmailTemplate).toHaveBeenCalledWith(expect.objectContaining({
    body: 'Hello {missing}.', rules: expect.objectContaining({ progress_scope: { kind: 'phase', phase_key: '' } }),
  }), expect.any(AbortSignal))
  expect(host.textContent).toContain('Progress scope is invalid.')
  expect(host.textContent).toContain('Unknown field {missing}.')
  expect(host.textContent).toContain(warning.message)

  const body = host.querySelector('textarea')!
  act(() => {
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(body, 'Hello there.')
    body.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await act(async () => vi.advanceTimersByTimeAsync(400))
  expect(host.textContent).toContain('Progress scope is invalid.')
  expect(host.textContent).not.toContain('Unknown field')
  expect(host.textContent).not.toContain(warning.message)
})

it('resets catch-up and cutoff on manual, sends the loaded version, and shows the stale response', async () => {
  const error = 'This email template changed after this screen was opened. Refresh the latest version before saving.'
  api.saveCohortEmailTemplate.mockResolvedValue({ data: null, error, errorCode: 'stale_resource', status: 409 })
  const onSaved = vi.fn()
  await act(async () => root.render(<EmailTemplateEditor version={{ ...version, warnings: [warning], rules: {
    ...version.rules, trigger: { kind: 'first_enrollment' }, late_joiner_policy: 'catch_up',
    validity: { kind: 'phase_week_end', phase_key: 'intro', week: 1 },
    variants: [{
      key: 'access', progress_filter: 'not_started', enabled: true, category: 'required_logistics',
      subject: 'Need help?', body: 'Welcome to class.',
    }],
  } }} fields={[]} roles={defaults.roles} onSaved={onSaved} onClose={vi.fn()} />))
  expect(host.textContent).toContain(warning.message)
  expect(host.textContent).toContain('Variant subject')
  expect(host.textContent).toContain('Variant body')
  select('Trigger', 'manual')
  expect(host.textContent).not.toContain('Catch up late joiners')
  expect(host.textContent).not.toContain('Send cutoff')

  await act(async () => host.querySelector<HTMLButtonElement>('button[type=submit]')!.click())
  expect(api.saveCohortEmailTemplate).toHaveBeenCalledWith(expect.objectContaining({
    template_key: 'welcome', base_version: 1, rules: expect.objectContaining({
      trigger: { kind: 'manual' }, late_joiner_policy: 'skip', validity: { kind: 'first_eligible_day' },
    }),
  }))
  expect(host.querySelector('[role=alert]')?.textContent).toBe(error)
  expect(onSaved).not.toHaveBeenCalled()
})

it('shows the resolved role after resetting a field alias to its default', async () => {
  api.saveCohortEmailSettings.mockResolvedValue({ data: {} })
  const updated = { ...defaults, field_alias_bindings: { instructor_name: 'lead_instructor' } }
  const render = (settings: SchoolDefaults) => root.render(
    <SchoolEmailAuthoringDefaults defaults={settings} onSaved={vi.fn()} />,
  )
  await act(async () => render(defaults))
  const control = select('Use sender role', '')
  await act(async () => control.form!.querySelector<HTMLButtonElement>('button[type=submit]')!.click())
  expect(api.saveCohortEmailSettings).toHaveBeenCalledWith({ defaults: { field_alias_bindings: { instructor_name: null } } })
  await act(async () => render(updated))
  expect([...host.querySelectorAll('select')].at(-1)?.value).toBe('lead_instructor')
})
