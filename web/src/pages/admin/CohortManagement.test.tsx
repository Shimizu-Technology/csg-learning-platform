// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { CohortManagement } from './CohortManagement'

const state = vi.hoisted(() => ({
  createCohort: vi.fn(), getCohorts: vi.fn(), getCurricula: vi.fn(), getClassTemplates: vi.fn(),
  admin: true, templatesEnabled: false, refresh: vi.fn(),
}))
vi.mock('../../lib/api', () => ({ api: state }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { is_admin: state.admin }, schoolFeatures: { class_templates: state.templatesEnabled } }) }))
vi.mock('../../contexts/CohortContext', () => ({ useCohortContext: () => ({ refreshCohorts: state.refresh }) }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn(), error: vi.fn() }) }))
;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true
let root: Root, container: HTMLDivElement
beforeEach(() => {
  vi.clearAllMocks(); state.admin = true; state.templatesEnabled = false
  state.getCohorts.mockResolvedValue({ data: { cohorts: [] } })
  state.getCurricula.mockResolvedValue({ data: { curricula: [{ id: 1, name: 'Python' }] } })
  state.getClassTemplates.mockResolvedValue({ data: { templates: [], staff: [], time_zone: 'America/Chicago' } })
  state.createCohort.mockResolvedValue({ data: null, error: 'Test stops before navigation' })
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
})
afterEach(() => { act(() => root.unmount()); container.remove() })
const render = (path = '/') => act(async () => root.render(<MemoryRouter initialEntries={[path]}><CohortManagement /></MemoryRouter>))
const click = (label: string) => act(async () => {
  const button = [...container.querySelectorAll('button')].find(element => element.textContent?.trim() === label)
  expect(button, label).toBeDefined()
  button!.click()
})
const input = async (label: string, value: string) => act(async () => {
  const field = [...container.querySelectorAll('label')].find(el => el.textContent?.includes(label))!
  const element = document.getElementById(field.htmlFor) as HTMLInputElement | HTMLSelectElement
  Object.getOwnPropertyDescriptor(element.tagName === 'SELECT' ? HTMLSelectElement.prototype : HTMLInputElement.prototype, 'value')!.set!.call(element, value)
  element.dispatchEvent(new Event(element.tagName === 'SELECT' ? 'change' : 'input', { bubbles: true }))
})
it('lets an admin create a self-paced cohort with checkout explicitly off', async () => {
  await render()
  await click('New cohort')
  expect(container.textContent).toContain('Self-paced course')
  await input('Cohort name', 'New Python offering')
  await input('Curriculum', '1')
  await input('Start date', '2026-12-01')
  await act(async () => container.querySelector<HTMLInputElement>('input[type=radio][value=self_paced]')!.click())
  expect(container.textContent).toContain('Checkout stays off')
  await act(async () => container.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
  expect(state.createCohort).toHaveBeenCalledWith(expect.objectContaining({ name: 'New Python offering', course_delivery: 'self_paced', public_checkout_enabled: false }))
})

it.each([true, false])('opens the existing form without choices when no templates are available (switch enabled = %s)', async enabled => {
  state.templatesEnabled = enabled
  await render()
  await click('New cohort')
  expect(container.querySelector('form h2')?.textContent).toBe('Create new cohort')
  expect(container.textContent).toContain('Curriculum')
  expect(container.textContent).toContain('Self-paced course')
  expect(container.textContent).not.toContain('Start blank')
  expect(container.textContent).not.toContain('Start from a class template')
  expect(state.getClassTemplates).toHaveBeenCalledTimes(enabled ? 1 : 0)
})

it('offers both paths and opens the existing form when choosing Start blank', async () => {
  state.templatesEnabled = true
  state.getClassTemplates.mockResolvedValue({ data: { templates: [{ id: 42 }] } })
  await render('/?create=true')
  expect(container.textContent).toContain('Start from a class template')
  const heading = container.querySelector('section h2')
  expect(heading?.textContent).toBe('Create new cohort')
  expect(document.activeElement).toBe(heading)
  expect(container.querySelector('form')).toBeNull()
  await click('Start blank')
  expect(container.querySelector('form h2')).toBe(document.activeElement)
  expect(container.textContent).toContain('Curriculum')
  await click('Cancel')
  expect(document.activeElement?.textContent).toBe('New cohort')
  await click('New cohort')
  expect(container.textContent).toContain('Start from a class template')
  expect(container.querySelector('form')).toBeNull()
})

it('opens blank creation on a template lookup error and can retry the lookup', async () => {
  state.templatesEnabled = true
  state.getClassTemplates.mockRejectedValueOnce(new Error('Unavailable'))
    .mockResolvedValueOnce({ data: { templates: [{ id: 42 }] } })
  await render('/?create=true')
  expect(container.textContent).toContain('Could not check for class templates.')
  expect(container.querySelector('form')).not.toBeNull()
  await click('Retry')
  expect(container.textContent).toContain('Start from a class template')
  expect(container.querySelector('form')).toBeNull()
})

it('does not offer creation to an instructor', async () => {
  state.admin = false
  state.templatesEnabled = true
  await render()
  expect(container.textContent).not.toContain('New cohort')
  expect(state.getClassTemplates).not.toHaveBeenCalled()
})

const statuses = ['active', 'upcoming', 'completed', 'archived']
const cohorts = statuses.map((status, i) => ({
  id: i + 1, name: `Example ${status}`, status, start_date: '2027-03-01',
  curriculum_name: 'Python', enrolled_count: 0,
}))

it('finds a running cohort to copy from the New cohort panel even when filtering to past cohorts', async () => {
  state.templatesEnabled = true
  state.getClassTemplates.mockResolvedValue({ data: { templates: [{ id: 42 }], staff: [], time_zone: 'America/Chicago' } })
  state.getCohorts.mockResolvedValue({ data: { cohorts } })
  await render('/?status=inactive')
  await click('New cohort')
  const disclosure = container.querySelector('details')!
  expect(disclosure.querySelector('summary')?.textContent).toBe('Copy cohort setup')
  expect([...disclosure.querySelectorAll('button')].map(button => button.textContent)).toEqual(['Example active'])
  expect(disclosure.querySelector('button')?.getAttribute('aria-label')).toBe('Copy cohort setup for Example active')
  await act(async () => disclosure.querySelector('summary')!.click())
  await click('Example active')
  expect(container.querySelector('[role="dialog"] h2')?.textContent).toBe('Copy cohort setup')
  expect(container.querySelector<HTMLInputElement>('input[name="name"]')?.value).toBe('Example active (copy)')
})

it.each([true, false])('shows the appropriate cohort actions with class templates enabled = %s', async enabled => {
  state.templatesEnabled = enabled
  state.getCohorts.mockResolvedValue({ data: { cohorts } })
  await render('/?status=all')

  const actions = [...container.querySelectorAll('button[aria-label]')]
    .filter(button => ['Copy cohort setup', 'Clone cohort'].includes(button.textContent || ''))
  expect(actions.map(button => [button.textContent, button.getAttribute('aria-label')])).toEqual(
    enabled ? [['Copy cohort setup', 'Copy cohort setup for Example active']]
      : statuses.map(status => ['Clone cohort', `Clone Example ${status}`]),
  )
})

it.each([
  ['Start from a class template', 'pointer'],
  ['Start from a class template', 'keyboard'],
  ['Copy cohort setup', 'pointer'],
  ['Copy cohort setup', 'keyboard'],
  ['Example active', 'pointer'],
])('returns focus to %s after %s activation', async (label, inputMethod) => {
  state.templatesEnabled = true
  state.getCohorts.mockResolvedValue({ data: { cohorts } })
  state.getClassTemplates.mockResolvedValueOnce({ data: { templates: [{ id: 42 }] } })
  await render('/?create=true')

  if (label === 'Example active') {
    await act(async () => container.querySelector('summary')!.click())
  }
  const opener = [...container.querySelectorAll('button')].find(button => button.textContent === label)!
  if (inputMethod === 'keyboard') opener.focus()
  else expect(document.activeElement).not.toBe(opener)

  // jsdom does not synthesize a click from Enter. Dispatch the click a keyboard
  // activation produces, or a pointer click that leaves focus alone like WebKit.
  await act(async () => opener.dispatchEvent(new MouseEvent('click', {
    bubbles: true,
    detail: inputMethod === 'keyboard' ? 0 : 1,
  })))
  const close = container.querySelector<HTMLButtonElement>('[role="dialog"] button[aria-label^="Close "]')!
  close.focus()
  expect(document.activeElement).toBe(close)
  await act(async () => close.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })))

  expect(container.querySelector('[role="dialog"]')).toBeNull()
  expect(document.activeElement).toBe(opener)
})
