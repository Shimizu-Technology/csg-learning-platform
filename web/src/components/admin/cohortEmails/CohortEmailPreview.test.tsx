// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import { CohortEmailPreview } from './CohortEmailPreview'
import type { EmailConfiguration } from './configurationFields'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const schoolTimeZone = 'America/Chicago'

const baseDraft: EmailConfiguration = {
  phase_bindings: { live: { label: 'Live' } },
  class_schedule_override: null,
  approved_resource_links: [],
  field_alias_bindings: {},
  sequence_overrides: {
    mode: 'inherit',
    entries: [
      { key: 'entry_1', template_key: 'purchase_check_in', template_version_id: 101, variant_overrides: {} },
      { key: 'entry_2', template_key: 'orientation_checklist', template_version_id: 102, variant_overrides: {} },
    ],
    omitted_keys: [],
  },
  send_window_override: {},
  updated_at: '2026-12-10T00:00:00Z',
  school_time_zone: schoolTimeZone,
  inherited_send_window: { weekdays: ['monday'], start_minute: 540, end_minute: 600 },
  validation_errors: [],
  resolved_phases: {},
  templates: [
    {
      id: 101,
      template_key: 'purchase_check_in',
      name: 'Purchase check-in',
      version: 1,
      cohort_id: null,
      archived_at: null,
      selectable: true,
      variants: [],
      recipient_local_send_window: true,
    },
    {
      id: 102,
      template_key: 'orientation_checklist',
      name: 'Pre-course environment setup and orientation checklist',
      version: 2,
      cohort_id: null,
      archived_at: null,
      selectable: true,
      variants: [],
      recipient_local_send_window: true,
    },
    {
      id: 103,
      template_key: 'other_purchase_check_in',
      name: 'Purchase check-in',
      version: 3,
      cohort_id: null,
      archived_at: null,
      selectable: true,
      variants: [],
      recipient_local_send_window: true,
    },
  ],
  modules: [],
  sessions: [],
  roles: {},
}

let host: HTMLDivElement
let root: Root

beforeEach(() => {
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})

afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
  vi.restoreAllMocks()
})

function control(name: string) {
  const label = [...host.querySelectorAll('label')].find((element) => element.firstElementChild?.textContent === name)
  return label!.control as HTMLSelectElement
}

async function selectOption(name: string, value: string) {
  await act(async () => {
    const field = control(name)
    field.value = value
    field.dispatchEvent(new Event('change', { bubbles: true }))
  })
}

it('uses compact native select options with wrapping selected detail and previews a long template name', async () => {
  const recipientsSpy = vi.spyOn(api, 'getCohortEmailPreviewRecipients').mockResolvedValue({
    data: { recipients: [{ user_id: 9, name: 'Demo Ada', pending: true }] },
    error: null,
  })
  const previewSpy = vi.spyOn(api, 'previewCohortEmail').mockResolvedValue({
    data: {
      subject: 'Pre-course environment setup and orientation checklist',
      body: 'Welcome to class.',
      footer: '<p>Manage preferences</p>',
      signature: { name: 'Casey Coach', title: 'Lead instructor' },
      timing: {
        status: 'awaiting_event',
        send_at: null,
        send_zone: schoolTimeZone,
        school_zone: schoolTimeZone,
        school_fallback: false,
        target_date: null,
        cutoff_at: null,
        linked_lesson_access: null,
        trigger_event: 'purchase_fulfillment',
        trigger_date: null,
        trigger_zone: schoolTimeZone,
        personal_start_date: '2027-03-20',
      },
    },
    error: null,
  })

  await act(async () => {
    root.render(
      <MemoryRouter>
        <CohortEmailPreview cohortId={7} draft={baseDraft} dirty={false} canSendTest={false} />
      </MemoryRouter>,
    )
  })

  const emailSelect = control('Email to preview')
  expect(emailSelect.className).toContain('min-h-11')
  expect(emailSelect.getAttribute('aria-describedby')).toBeNull()
  expect([...emailSelect.options].map((option) => option.textContent)).toEqual([
    'Choose an email',
    'Email 1 · Purchase check-in',
    'Email 2 · Pre-course environment setup and orientation checklist',
    'v1 · Purchase check-in',
    'v2 · Pre-course environment setup and orientation checklist',
    'v3 · Purchase check-in',
  ])

  await selectOption('Email to preview', 'entry:entry_2')
  expect(recipientsSpy).toHaveBeenCalledWith(7, { entry_key: 'entry_2' }, expect.any(AbortSignal))

  const detailId = emailSelect.getAttribute('aria-describedby')
  expect(detailId).toBeTruthy()
  const detail = document.getElementById(detailId!)
  expect(detail?.textContent).toBe('Pre-course environment setup and orientation checklist · Email 2 · Version 2')

  await selectOption('Learner', '9')
  const previewButton = [...host.querySelectorAll('button')].find((btn) => btn.textContent === 'Preview for learner')!
  expect(previewButton.className).toContain('min-h-11')
  await act(async () => previewButton.click())

  expect(previewSpy).toHaveBeenCalledWith(7, { entry_key: 'entry_2', recipient_user_id: 9 })
  expect(host.querySelector('[aria-live="polite"]')?.textContent).toContain('Awaiting personal start event')
  expect(host.querySelector('[aria-live="polite"]')?.textContent).toContain('Pre-course environment setup and orientation checklist')

  await selectOption('Email to preview', 'template:other_purchase_check_in')
  expect(recipientsSpy).toHaveBeenLastCalledWith(7, { template_key: 'other_purchase_check_in' }, expect.any(AbortSignal))
  expect(document.getElementById(emailSelect.getAttribute('aria-describedby')!)?.textContent)
    .toBe('Purchase check-in · Template library · Version 3')

  await selectOption('Email to preview', 'template:orientation_checklist')
  expect(document.getElementById(emailSelect.getAttribute('aria-describedby')!)?.textContent)
    .toBe('Pre-course environment setup and orientation checklist · Template library · Version 2')
})
