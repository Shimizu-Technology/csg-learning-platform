// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { SchoolEmailSettingsPanel } from './SchoolEmailSettingsPanel'

const mocks = vi.hoisted(() => ({
  useAuthContext: vi.fn(),
  success: vi.fn(),
  confirm: vi.fn(),
}))

vi.mock('../../../contexts/AuthContext', () => ({ useAuthContext: mocks.useAuthContext }))
vi.mock('../../../contexts/ConfirmContext', () => ({ useConfirm: () => mocks.confirm }))
vi.mock('../../../contexts/ToastContext', () => ({ useToast: () => ({ success: mocks.success }) }))
vi.mock('../../../lib/api', () => ({
  api: { getCohortEmailSettings: vi.fn(), saveCohortEmailSettings: vi.fn() },
}))

type Settings = components['schemas']['CohortEmailSettings']
const settings = (overrides: Partial<Settings> = {}): Settings => ({
  enabled: false,
  can_enable: false,
  reply_to_configured: false,
  sender_ready: true,
  ...overrides,
})

let root: Root
let container: HTMLDivElement

beforeEach(() => {
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  container = document.createElement('div')
  document.body.append(container)
  root = createRoot(container)
})

afterEach(() => {
  act(() => root.unmount())
  container.remove()
  vi.resetAllMocks()
  vi.unstubAllGlobals()
})

const render = () => act(async () => root.render(<SchoolEmailSettingsPanel />))
const button = (label: string) =>
  [...container.querySelectorAll('button')].find((item) => item.textContent?.trim() === label)

it('lets the owner prefill and confirm the suggested Reply-To before enabling cohort email', async () => {
  const suggestedEmail = 'support@example.test'
  const confirmed = settings({ can_enable: true, reply_to_configured: true })
  mocks.useAuthContext.mockReturnValue({ user: { is_platform_owner: true }, schoolFeatures: {} })
  vi.mocked(api.getCohortEmailSettings).mockResolvedValue({
    data: settings({ can_enable: true, suggested_support_email: suggestedEmail }),
    error: null,
  })
  vi.mocked(api.saveCohortEmailSettings)
    .mockResolvedValueOnce({ data: confirmed, error: null })
    .mockResolvedValueOnce({ data: { ...confirmed, enabled: true }, error: null })

  await render()
  const address = container.querySelector('input')
  expect(address?.value).toBe('')
  expect(button('Confirm Reply-To')?.disabled).toBe(true)
  expect(button('Turn on cohort email')?.disabled).toBe(true)

  await act(async () => button('Use school support address')!.click())
  expect(address?.value).toBe(suggestedEmail)
  expect(api.saveCohortEmailSettings).not.toHaveBeenCalled()

  await act(async () => button('Confirm Reply-To')!.click())
  expect(api.saveCohortEmailSettings).toHaveBeenCalledWith({ cohort_email_reply_to: suggestedEmail })
  expect(button('Turn on cohort email')?.disabled).toBe(false)

  await act(async () => button('Turn on cohort email')!.click())
  expect(api.saveCohortEmailSettings).toHaveBeenLastCalledWith({ enabled: true })
  expect(button('Turn off cohort email')).toBeDefined()
})

it('gives an enabled school admin only the disable control', async () => {
  mocks.useAuthContext.mockReturnValue({ user: { is_platform_owner: false }, schoolFeatures: { cohort_emails: true } })
  vi.mocked(api.getCohortEmailSettings).mockResolvedValue({
    data: settings({ enabled: true, reply_to_configured: true }),
    error: null,
  })
  vi.mocked(api.saveCohortEmailSettings).mockResolvedValue({
    data: settings({ reply_to_configured: true }),
    error: null,
  })

  await render()
  expect(container.querySelector('input')).toBeNull()
  expect([...container.querySelectorAll('button')].map((item) => item.textContent?.trim())).toEqual(['Turn off cohort email'])

  mocks.confirm.mockResolvedValueOnce(false)
  await act(async () => button('Turn off cohort email')!.click())
  expect(mocks.confirm).toHaveBeenCalledWith(expect.objectContaining({
    title: 'Turn off cohort email?',
    description: expect.stringContaining('Cohort emails stop right away for every cohort in this school'),
    note: expect.stringMatching(/hidden for school admins\. Only the platform owner can turn cohort email back on\..*approved again/),
    confirmLabel: 'Turn off cohort email', tone: 'danger',
  }))
  expect(api.saveCohortEmailSettings).not.toHaveBeenCalled()
  expect(button('Turn off cohort email')).toBeDefined()

  mocks.confirm.mockResolvedValueOnce(true)
  await act(async () => button('Turn off cohort email')!.click())
  expect(api.saveCohortEmailSettings).toHaveBeenCalledWith({ enabled: false })
  expect(container.childElementCount).toBe(0)
})

it('tells the platform owner that school admins lose the panel until they turn it back on', async () => {
  mocks.useAuthContext.mockReturnValue({ user: { is_platform_owner: true }, schoolFeatures: { cohort_emails: true } })
  vi.mocked(api.getCohortEmailSettings).mockResolvedValue({
    data: settings({ enabled: true, can_enable: true, reply_to_configured: true }), error: null,
  })
  mocks.confirm.mockResolvedValueOnce(false)
  await render()
  await act(async () => button('Turn off cohort email')!.click())
  expect(mocks.confirm).toHaveBeenCalledWith(expect.objectContaining({
    note: expect.stringContaining('School admins won’t see this panel or the email template library until you turn cohort email back on.'),
  }))
  expect(api.saveCohortEmailSettings).not.toHaveBeenCalled()
})

it('renders nothing and skips loading for a never-enabled school admin', async () => {
  mocks.useAuthContext.mockReturnValue({ user: { is_platform_owner: false }, schoolFeatures: {} })
  vi.mocked(api.getCohortEmailSettings).mockReturnValue(new Promise(() => {}))

  await render()
  expect(container.childElementCount).toBe(0)
  expect(api.getCohortEmailSettings).not.toHaveBeenCalled()
})
