// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { beforeEach, afterEach, describe, it, expect, vi } from 'vitest'
import { FeatureSettings } from './FeatureSettings'
const api = vi.hoisted(() => ({ getFeatureSettings: vi.fn(), saveFeatureSettings: vi.fn() }))
const useAuthContext = vi.hoisted(() => vi.fn())
vi.mock('../../lib/api', () => ({ api }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext }))
let root: Root, container: HTMLDivElement
const data = { features: { recordings: true }, defaults: { recordings: true }, overrides: {}, public_catalog_mode: 'automatic' }
beforeEach(() => {
  useAuthContext.mockReturnValue({ user: null, schoolSlug: null, syncSession: vi.fn() })
  api.getFeatureSettings.mockResolvedValue({ data }); api.saveFeatureSettings.mockResolvedValue({ data })
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
})
afterEach(() => { act(() => root.unmount()); container.remove(); vi.clearAllMocks() })
it('saves school changes including public catalog preference', async () => {
  await act(async () => root.render(<FeatureSettings />))
  const select = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-recordings]')!
  await act(async () => { select.value = 'off'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenCalledWith({ features: { recordings: false }, public_catalog_mode: 'automatic' }, undefined)
  expect(container.textContent).toContain('Features saved')
})

it('disables Class templates for school admins and omits it when saving other features', async () => {
  useAuthContext.mockReturnValue({ user: { is_platform_owner: false }, schoolSlug: 'sample-school' })
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { ...data.features, class_templates: true } } })
  await act(async () => root.render(<FeatureSettings />))

  const templates = container.querySelector<HTMLSelectElement>('[aria-describedby=feature-help-class_templates]')!
  expect(templates.disabled).toBe(true)
  expect(templates.value).toBe('on')
  expect(container.querySelector('#feature-help-class_templates')?.textContent).toBe('Not available for schools yet')

  const recordings = container.querySelector<HTMLSelectElement>('[aria-describedby=feature-help-recordings]')!
  await act(async () => { recordings.value = 'off'; recordings.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenCalledWith({ features: { recordings: false }, public_catalog_mode: 'automatic' }, undefined)
})

it('lets the platform owner turn on Class templates', async () => {
  const syncSession = vi.fn()
  useAuthContext.mockReturnValue({ user: { is_platform_owner: true }, schoolSlug: 'sample-school', syncSession })
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { ...data.features, class_templates: false } } })
  api.saveFeatureSettings.mockResolvedValue({ data: { ...data, features: { ...data.features, class_templates: true } } })
  await act(async () => root.render(<FeatureSettings />))

  const templates = container.querySelector<HTMLSelectElement>('[aria-describedby=feature-help-class_templates]')!
  expect(templates.disabled).toBe(false)
  await act(async () => { templates.value = 'on'; templates.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenCalledWith({
    features: { recordings: true, class_templates: true }, public_catalog_mode: 'automatic',
  }, undefined)
  expect(syncSession).toHaveBeenCalledOnce()
})

it.each([false, true])('disables Holidays for school admins and omits its saved value (%s)', async (enabled) => {
  useAuthContext.mockReturnValue({
    syncSession: vi.fn(), schoolSlug: 'alpha', user: { is_admin: true, is_platform_owner: false },
  })
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { ...data.features, learning_skip_dates: enabled } } })

  await act(async () => root.render(<FeatureSettings />))

  const holiday = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-learning_skip_dates]')!
  expect(holiday.disabled).toBe(true)
  expect(holiday.value).toBe(enabled ? 'on' : 'off')
  expect(container.querySelector('#feature-help-learning_skip_dates')?.textContent).toBe('Not available for schools yet')
  const recordings = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-recordings]')!
  await act(async () => { recordings.value = 'off'; recordings.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())

  expect(api.saveFeatureSettings).toHaveBeenCalledWith({ features: { recordings: false }, public_catalog_mode: 'automatic' }, undefined)
})

it('lets the platform owner enable Holidays', async () => {
  useAuthContext.mockReturnValue({
    syncSession: vi.fn(), schoolSlug: 'alpha', user: { is_admin: true, is_platform_owner: true },
  })
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { ...data.features, learning_skip_dates: false } } })

  await act(async () => root.render(<FeatureSettings />))

  const holiday = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-learning_skip_dates]')!
  expect(holiday.disabled).toBe(false)
  await act(async () => { holiday.value = 'on'; holiday.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())

  expect(api.saveFeatureSettings).toHaveBeenCalledWith({
    features: { recordings: true, learning_skip_dates: true }, public_catalog_mode: 'automatic',
  }, undefined)
})

it('omits a stored class dictation override from other changes while the school switch is off', async () => {
  useAuthContext.mockReturnValue({ user: { is_staff: true }, schoolSlug: 'sample-school' })
  api.getFeatureSettings.mockResolvedValue({
    data: { ...data, defaults: { ...data.defaults, voice_dictation: false }, overrides: { voice_dictation: true } },
  })
  const onDraftChange = vi.fn()
  await act(async () => root.render(<FeatureSettings cohortId={12} onDraftChange={onDraftChange} />))

  const recordings = container.querySelector<HTMLSelectElement>('[aria-describedby=feature-help-recordings]')!
  await act(async () => {
    recordings.value = 'off'
    recordings.dispatchEvent(new Event('change', { bubbles: true }))
  })

  expect(onDraftChange).toHaveBeenLastCalledWith({ recordings: false })
})

it('shows inherited values and persists explicit cohort overrides', async () => {
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  expect(container.textContent).toContain('Inherit → On')
  const select = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-recordings]')!
  await act(async () => { select.value = 'off'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenCalledWith({ features: { recordings: false } }, 12)
})

it('drops removed overrides before saving', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, overrides: { course_community: false, recordings: false } } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenCalledWith({ features: { recordings: false } }, 12)
})

it('shows resolved Off inheritance and saves inherit without turning it on', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { recordings: true }, defaults: { recordings: false }, overrides: { recordings: true } } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  const select = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-recordings]')!
  expect(select.textContent).toContain('Inherit → Off')
  expect(select.value).toBe('on')
  await act(async () => { select.value = 'inherit'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenCalledWith({ features: { recordings: null } }, 12)
})

it('keeps App inheritance Off even when the school switch is On and requires an explicit cohort choice', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { github_app: false }, defaults: { github_app: true }, overrides: {} } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  const label = [...container.querySelectorAll('label')].find(item => item.textContent?.startsWith('GitHub App access'))!
  const select = label.querySelector('select')!
  expect(select.value).toBe('inherit')
  expect(select.selectedOptions[0].textContent).toBe('Inherit → Off')
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: {} }, 12)
  await act(async () => { select.value = 'on'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: { github_app: true } }, 12)
})

it('keeps Course community (self-paced) inheritance Off even when school default is On and shows recommendation copy', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { self_paced_peer_space: false }, defaults: { self_paced_peer_space: true }, overrides: {} } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  const label = [...container.querySelectorAll('label')].find(item => item.textContent?.startsWith('Course community (self-paced)'))!
  expect(label.textContent).toContain('Lets self-paced learners talk in class chat. Recommended when 5 or more learners are enrolled.')
  const select = label.querySelector('select')!
  expect(select.value).toBe('inherit')
  expect(select.selectedOptions[0].textContent).toBe('Inherit → Off')
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: {} }, 12)
  await act(async () => { select.value = 'on'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: { self_paced_peer_space: true } }, 12)
})

it('keeps learner reminders Off by inheritance even when the school switch is On', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { learner_nudges: false }, defaults: { learner_nudges: true }, overrides: {} } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  const label = [...container.querySelectorAll('label')].find(item => item.textContent?.startsWith('Learner reminders'))!
  const select = label.querySelector('select')!
  expect(select.selectedOptions[0].textContent).toBe('Inherit → Off')
  await act(async () => { select.value = 'on'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: { learner_nudges: true } }, 12)
})

it('keeps GitHub webhooks Off by inheritance even when the school switch is On', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { github_webhooks: false }, defaults: { github_webhooks: true }, overrides: {} } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  const label = [...container.querySelectorAll('label')].find(item => item.textContent?.startsWith('GitHub webhooks'))!
  const select = label.querySelector('select')!
  expect(select.value).toBe('inherit')
  expect(select.selectedOptions[0].textContent).toBe('Inherit → Off')
  await act(async () => { select.value = 'on'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: { github_webhooks: true } }, 12)
})

it('keeps Reliable GitHub Redo issues Off by inheritance even when the school switch is On', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { github_issue_delivery_v2: false }, defaults: { github_issue_delivery_v2: true }, overrides: {} } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  const label = [...container.querySelectorAll('label')].find(item => item.textContent?.startsWith('Reliable GitHub Redo issues'))!
  const select = label.querySelector('select')!
  expect(select.value).toBe('inherit')
  expect(select.selectedOptions[0].textContent).toBe('Inherit → Off')
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: {} }, 12)
  await act(async () => { select.value = 'on'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: { github_issue_delivery_v2: true } }, 12)
})

it('keeps GitHub grade suggestions Off by inheritance even when the school switch is On', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { github_grade_suggestions: false }, defaults: { github_grade_suggestions: true }, overrides: {} } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  const label = [...container.querySelectorAll('label')].find(item => item.textContent?.startsWith('GitHub grade suggestions'))!
  const select = label.querySelector('select')!
  expect(select.value).toBe('inherit')
  expect(select.selectedOptions[0].textContent).toBe('Inherit → Off')
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: {} }, 12)
  await act(async () => { select.value = 'on'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: { github_grade_suggestions: true } }, 12)
})
it('keeps Hourly GitHub reconciliation Off by inheritance even when the school switch is On', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: { ...data, features: { github_reconciliation: false }, defaults: { github_reconciliation: true }, overrides: {} } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  const label = [...container.querySelectorAll('label')].find(item => item.textContent?.startsWith('Hourly GitHub reconciliation'))!
  const select = label.querySelector('select')!
  expect(select.value).toBe('inherit')
  expect(select.selectedOptions[0].textContent).toBe('Inherit → Off')
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: {} }, 12)
  await act(async () => { select.value = 'on'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: { github_reconciliation: true } }, 12)
})

it('saves the optional school observer setting separately from the attendance switch', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: {
    ...data, features: { attendance: true }, attendance_absence_threshold_default: 3, attendance_notify_observers: false,
  } })
  await act(async () => root.render(<FeatureSettings />))
  const notify = container.querySelector<HTMLInputElement>('input[type=checkbox]')!
  expect(notify.closest('label')?.textContent).toBe('Notify observers of attendance escalations')
  expect(notify.checked).toBe(false)
  await act(async () => notify.click())
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({
    features: { attendance: true }, attendance_notify_observers: true, public_catalog_mode: 'automatic',
  }, undefined)
})

it('shows the derived cohort default and sends the threshold and late rule as numbers', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: {
    ...data, features: { attendance: true }, defaults: { attendance: true }, overrides: {},
    attendance_inherited: true, attendance_absence_threshold_default: 3, attendance_lates_per_absence: null,
  } })
  await act(async () => root.render(<FeatureSettings cohortId={12} />))
  expect(container.querySelector('select[aria-describedby=feature-help-attendance] option:checked')?.textContent).toContain('Inherit → On')
  const number = (placeholder: string) => container.querySelector<HTMLInputElement>(`input[placeholder="${placeholder}"]`)!
  const edit = async (input: HTMLInputElement, value: string) => act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await edit(number('Default: 3'), '4')
  await edit(number('Off'), '2')
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({
    features: {}, attendance_absence_threshold: 4, attendance_lates_per_absence: 2,
  }, 12)
})

it('previews the draft delivery mode while preserving an explicit attendance override', async () => {
  api.getFeatureSettings.mockResolvedValue({ data: {
    ...data, features: { attendance: true }, defaults: { attendance: true }, overrides: { attendance: true },
    attendance_inherited: true,
  } })
  await act(async () => root.render(<FeatureSettings cohortId={12} courseDelivery="self_paced" />))
  const select = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-attendance]')!
  expect(select.value).toBe('on')
  expect(select.options[0].textContent).toContain('Inherit → Off')
  await act(async () => root.render(<FeatureSettings cohortId={12} courseDelivery="program" />))
  expect(select.value).toBe('on')
  expect(select.options[0].textContent).toContain('Inherit → On')
})

it('lets a school admin turn off dictation while reserving enable for the platform owner', async () => {
  useAuthContext.mockReturnValue({ user: { is_platform_owner: false }, schoolSlug: 'actualize' })
  const enabled = { ...data, features: { ...data.features, voice_dictation: true } }
  api.getFeatureSettings.mockResolvedValue({ data: enabled })
  api.saveFeatureSettings.mockResolvedValue({ data: enabled })
  await act(async () => root.render(<FeatureSettings />))

  const select = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-voice_dictation]')!
  expect(select.value).toBe('on')
  expect(select.querySelector('option[value=on]')).toHaveProperty('disabled', true)
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ features: { recordings: true }, public_catalog_mode: 'automatic' }, undefined)

  await act(async () => { select.value = 'off'; select.dispatchEvent(new Event('change', { bubbles: true })) })
  await act(async () => container.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({
    features: { recordings: true, voice_dictation: false }, public_catalog_mode: 'automatic',
  }, undefined)
})

describe('turning private calendars back on', () => {
  const owner = { user: { is_platform_owner: true }, schoolSlug: 'sample-school', syncSession: vi.fn() }
  const off = { ...data, features: { ...data.features, calendar_subscriptions: false } }
  const button = (label: string) =>
    // Modal exit copies left in document.body are inert, so look only in the live tree.
    Array.from(container.querySelectorAll('button')).find((item) => item.textContent?.includes(label)) as HTMLButtonElement | undefined

  async function turnOnAndSave() {
    const select = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-calendar_subscriptions]')!
    expect(select.disabled).toBe(false)
    await act(async () => { select.value = 'on'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    await act(async () => button('Save features')!.click())
  }

  it.each([
    ['Turn back on and restore them', 'restore'],
    ['Turn back on and revoke them all', 'revoke'],
  ] as const)('asks the owner what happens to paused links, then saves the choice (%s)', async (label, choice) => {
    useAuthContext.mockReturnValue(owner)
    api.getFeatureSettings.mockResolvedValue({ data: { ...off, paused_calendar_links: 3 } })
    api.saveFeatureSettings.mockResolvedValue({ data: { ...data, features: { ...data.features, calendar_subscriptions: true } } })
    await act(async () => root.render(<FeatureSettings />))

    await turnOnAndSave()
    expect(api.saveFeatureSettings).not.toHaveBeenCalled()
    const dialog = container.querySelector('[role=dialog]')!
    expect(dialog.textContent).toContain('3 private calendar links were paused.')
    expect(button('Turn back on and restore them')).toBeTruthy()
    expect(button('Turn back on and revoke them all')).toBeTruthy()

    await act(async () => button(label)!.click())
    expect(api.saveFeatureSettings).toHaveBeenCalledWith({
      features: { recordings: true, calendar_subscriptions: true },
      public_catalog_mode: 'automatic',
      paused_calendar_links: choice,
    }, undefined)
    expect(container.querySelector('[role=dialog]')).toBeNull()
    expect(container.textContent).toContain(choice === 'revoke' ? 'Paused calendar links were revoked' : 'Features saved.')
  })

  it('cancelling the choice saves nothing', async () => {
    useAuthContext.mockReturnValue(owner)
    api.getFeatureSettings.mockResolvedValue({ data: { ...off, paused_calendar_links: 1 } })
    await act(async () => root.render(<FeatureSettings />))

    await turnOnAndSave()
    expect(container.querySelector('[role=dialog]')!.textContent).toContain('1 private calendar link was paused.')
    await act(async () => button('Cancel')!.click())
    expect(container.querySelector('[role=dialog]')).toBeNull()
    expect(api.saveFeatureSettings).not.toHaveBeenCalled()
  })

  it('turns calendars back on without asking when no links are paused', async () => {
    useAuthContext.mockReturnValue(owner)
    api.getFeatureSettings.mockResolvedValue({ data: off })
    await act(async () => root.render(<FeatureSettings />))

    await turnOnAndSave()
    expect(container.querySelector('[role=dialog]')).toBeNull()
    expect(api.saveFeatureSettings).toHaveBeenCalledWith({
      features: { recordings: true, calendar_subscriptions: true }, public_catalog_mode: 'automatic',
    }, undefined)
  })

  it('refreshes the session after the calendar switch changes, so staff screens see it', async () => {
    const syncSession = vi.fn()
    useAuthContext.mockReturnValue({ ...owner, syncSession })
    api.getFeatureSettings.mockResolvedValue({ data: off })
    api.saveFeatureSettings.mockResolvedValue({ data: { ...data, features: { ...data.features, calendar_subscriptions: true } } })
    await act(async () => root.render(<FeatureSettings />))

    await turnOnAndSave()
    expect(syncSession).toHaveBeenCalledOnce()

    // Saving again with the switch unchanged leaves the session alone.
    await act(async () => button('Save features')!.click())
    expect(api.saveFeatureSettings).toHaveBeenCalledTimes(2)
    expect(syncSession).toHaveBeenCalledOnce()
  })

  it('asks when the server reports links paused after the page loaded', async () => {
    useAuthContext.mockReturnValue(owner)
    api.getFeatureSettings
      .mockResolvedValueOnce({ data: off })
      .mockResolvedValueOnce({ data: { ...off, paused_calendar_links: 2 } })
    api.saveFeatureSettings
      .mockResolvedValueOnce({ data: null, error: '2 private calendar links were paused.', status: 409, errorCode: 'paused_calendar_links_choice_required' })
      .mockResolvedValueOnce({ data: { ...data, features: { ...data.features, calendar_subscriptions: true } } })
    await act(async () => root.render(<FeatureSettings />))

    await turnOnAndSave()
    expect(container.querySelector('[role=dialog]')!.textContent).toContain('2 private calendar links were paused.')
    await act(async () => button('Turn back on and restore them')!.click())
    expect(api.saveFeatureSettings).toHaveBeenLastCalledWith(expect.objectContaining({ paused_calendar_links: 'restore' }), undefined)
  })

  it('shows Private calendars to school admins as owner-only', async () => {
    useAuthContext.mockReturnValue({ user: { is_platform_owner: false }, schoolSlug: 'sample-school', syncSession: vi.fn() })
    api.getFeatureSettings.mockResolvedValue({ data: { ...off, paused_calendar_links: 4 } })
    await act(async () => root.render(<FeatureSettings />))

    const select = container.querySelector<HTMLSelectElement>('select[aria-describedby=feature-help-calendar_subscriptions]')!
    expect(select.disabled).toBe(true)
    expect(container.querySelector('#feature-help-calendar_subscriptions')?.textContent).toBe('Not available for schools yet')
    await act(async () => button('Save features')!.click())
    expect(container.querySelector('[role=dialog]')).toBeNull()
    expect(api.saveFeatureSettings).toHaveBeenCalledWith({ features: { recordings: true }, public_catalog_mode: 'automatic' }, undefined)
  })
})
