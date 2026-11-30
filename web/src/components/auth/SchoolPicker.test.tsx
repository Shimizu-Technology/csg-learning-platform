// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { createMemoryRouter, Outlet, RouterProvider } from 'react-router-dom'
import { afterEach, expect, it, vi } from 'vitest'
import { beginUpload } from '../../lib/uploadActivity'
import { LeaveGuardProvider, useLeaveGuard } from '../../lib/useLeaveGuard'
import ProtectedRoute from './ProtectedRoute'
import { CommunityStandardsGate } from './CommunityStandardsGate'
import { SchoolSwitchDialog } from './SchoolPicker'

const auth = vi.hoisted(() => ({
  isSignedIn: true, isLoading: false, accessDenied: false, user: null,
  schoolSlug: 'csg' as string | null, schoolSelectionRequired: false,
  schools: [{ slug: 'csg', name: 'Code School of Guam' }, { slug: 'pacific-demo', name: 'Pacific Demo School' }],
  selectSchool: vi.fn(),
  getMySchools: vi.fn(async (): Promise<unknown> => ({})),
}))
vi.mock('../../lib/api', () => ({ api: { getMySchools: auth.getMySchools } }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => auth }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ error: vi.fn() }) }))

const roots: Array<ReturnType<typeof createRoot>> = []
afterEach(() => {
  for (const root of roots.splice(0)) act(() => root.unmount())
  document.body.innerHTML = ''
  auth.schoolSlug = 'csg'
  auth.schoolSelectionRequired = false
  auth.selectSchool.mockReset()
})

async function mount(element: React.ReactNode, path = '/dashboard') {
  const container = document.createElement('div')
  document.body.append(container)
  const root = createRoot(container)
  roots.push(root)
  const router = createMemoryRouter([{
    element: <LeaveGuardProvider>{element}<Outlet /></LeaveGuardProvider>,
    children: [{ path: '/editor', element: <p>Editor</p> }, { path: '/dashboard', element: <p>Today</p> }],
  }], { initialEntries: [path] })
  await act(async () => root.render(<RouterProvider router={router} />))
  return { container, router, root }
}

function button(container: ParentNode, name: string) {
  const found = Array.from(container.querySelectorAll('button')).find(item => item.textContent?.includes(name))
  if (!found) throw new Error(`Missing button ${name}`)
  return found
}

it('renders the ProtectedRoute picker and keeps it visible with an inline error on rejection', async () => {
  auth.schoolSlug = null
  auth.schoolSelectionRequired = true
  auth.selectSchool.mockRejectedValueOnce(new Error('School access required'))
  const { container } = await mount(<ProtectedRoute><p>Private route</p></ProtectedRoute>)
  expect(container.querySelector('h1')?.textContent).toBe('Choose a school')
  expect(container.textContent).not.toContain('Private route')
  const choice = button(container, 'Pacific Demo School')
  await act(async () => choice.click())
  expect(auth.selectSchool).toHaveBeenCalledWith('pacific-demo')
  expect(container.querySelector('[role="alert"]')?.textContent).toBe('School access required')
  expect(choice.getAttribute('aria-disabled')).toBe('false')
})

it.each(['/editor', '/dashboard'])('waits for the leave guard at %s before requesting a new school', async (origin) => {
  let answer!: (leave: boolean) => void
  const confirm = vi.fn(() => new Promise<boolean>(resolve => { answer = resolve }))
  const discard = vi.fn()
  const close = vi.fn()
  function EditorSwitch() {
    useLeaveGuard({ dirty: true, confirm, onDiscard: discard })
    return <SchoolSwitchDialog onClose={close} />
  }

  const { container, router } = await mount(<EditorSwitch />, origin)
  const dialog = container.querySelector('dialog')!
  const choice = button(dialog, 'Pacific Demo School')
  auth.selectSchool.mockImplementation(async () => {
    expect(router.state.location.pathname).toBe('/dashboard')
    return true
  })

  await act(async () => choice.click())
  expect(confirm).toHaveBeenCalledOnce()
  expect(dialog.open).toBe(false)
  expect(auth.selectSchool).not.toHaveBeenCalled()
  await act(async () => answer(false))
  expect(dialog.open).toBe(true)
  expect(router.state.location.pathname).toBe(origin)
  expect(discard).not.toHaveBeenCalled()
  expect(auth.selectSchool).not.toHaveBeenCalled()

  await act(async () => choice.click())
  await act(async () => answer(true))
  expect(discard).toHaveBeenCalledOnce()
  expect(auth.selectSchool).toHaveBeenCalledExactlyOnceWith('pacific-demo')
  expect(close).toHaveBeenCalledOnce()
})

it('disables school options while an upload is active', async () => {
  const { container } = await mount(<SchoolSwitchDialog onClose={vi.fn()} />, '/editor')
  let finish!: () => void
  act(() => { finish = beginUpload() })
  try {
    const choice = button(container, 'Pacific Demo School')
    expect(choice.getAttribute('aria-disabled')).toBe('true')
    expect(container.textContent).toContain('Finish or cancel your upload before switching schools')
    await act(async () => choice.click())
    expect(auth.selectSchool).not.toHaveBeenCalled()
  } finally {
    act(finish)
  }
  expect(button(container, 'Pacific Demo School').getAttribute('aria-disabled')).toBe('false')
})

it('offers an accessible school switch from the community guidelines gate', async () => {
  const { container } = await mount(<CommunityStandardsGate version="2026-11" onAccepted={vi.fn()} />)
  const trigger = button(container, 'Switch school')
  await act(async () => trigger.click())
  const dialog = container.querySelector('dialog')!
  expect(dialog.open).toBe(true)
  expect(dialog.querySelector('h2')?.textContent).toBe('Switch school')
  act(() => button(dialog, 'Cancel').click())
  expect(document.activeElement).toBe(trigger)

  let finish!: () => void
  act(() => { finish = beginUpload() })
  try {
    expect(trigger.disabled).toBe(true)
    expect(container.textContent).toContain('Finish or cancel your upload before switching schools')
  } finally {
    act(finish)
  }
})

it('shows independent pending counts only beside the matching schools', async () => {
  auth.getMySchools.mockResolvedValueOnce({ data: { schools: [
    { slug: 'csg', unread_notification_count: 2, unread_dm_count: 0 },
    { slug: 'pacific-demo', unread_notification_count: 3, unread_dm_count: 4 },
  ] } })
  const { container } = await mount(<SchoolSwitchDialog onClose={vi.fn()} />)
  expect(button(container, 'Code School of Guam').querySelector('.sr-only')?.textContent).toBe('2 unread')
  expect(button(container, 'Pacific Demo School').querySelector('.sr-only')?.textContent).toBe('7 unread')
})
