// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, expect, it, vi } from 'vitest'
import { AccountMenu } from './AccountMenu'

const auth = vi.hoisted(() => ({
  schools: undefined as Array<{ slug: string; name?: string }> | undefined,
  schoolSlug: undefined as string | undefined,
  user: undefined as { role: string; is_platform_owner: boolean; is_admin: boolean } | undefined,
}))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => auth }))
vi.mock('@clerk/clerk-react', () => ({
  useClerk: () => ({ signOut: vi.fn(), openUserProfile: vi.fn() }),
  useUser: () => ({ user: null }),
}))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ error: vi.fn() }) }))
vi.mock('../../lib/theme', () => ({ useTheme: () => ({ theme: 'light', preference: 'system', setPreference: vi.fn() }) }))

afterEach(() => {
  auth.schools = undefined
  auth.schoolSlug = undefined
  auth.user = undefined
})

// Snapshot captured from main (92642b5f). Normalize React's instance-specific IDs.
it.each([undefined, [{ slug: 'csg' }]])('preserves the CSG account menu with memberships %j', (schools) => {
  auth.schools = schools
  const wrapper = document.createElement('div')
  const root = createRoot(wrapper)
  try {
    act(() => root.render(<MemoryRouter><AccountMenu name="QA Student" role="student" /></MemoryRouter>))
    act(() => wrapper.querySelector('button')?.click())
    expect(wrapper.innerHTML.replaceAll(/_r_\w+_/g, 'account-menu')).toMatchSnapshot('main account menu')
  } finally {
    act(() => root.unmount())
  }
})

it('offers the school switch for two memberships and returns focus after cancel', async () => {
  auth.schools = [{ slug: 'csg', name: 'Code School of Guam' }, { slug: 'demo', name: 'Demo School' }]
  const wrapper = document.createElement('div')
  document.body.append(wrapper)
  const root = createRoot(wrapper)
  try {
    act(() => root.render(<MemoryRouter><AccountMenu name="QA Student" /></MemoryRouter>))
    const trigger = wrapper.querySelector('button')!
    act(() => trigger.click())
    const item = Array.from(wrapper.querySelectorAll<HTMLElement>('[role="menuitem"]')).find(el => el.textContent === 'Switch school')!
    expect(item.getAttribute('aria-haspopup')).toBe('dialog')
    act(() => item.click())
    const dialog = wrapper.querySelector('dialog')!
    expect(dialog.open).toBe(true)
    const cancel = Array.from(dialog.querySelectorAll('button')).find(el => el.textContent === 'Cancel')!
    await act(async () => cancel.click())
    expect(wrapper.querySelector('dialog')).toBeNull()
    expect(document.activeElement).toBe(trigger)
  } finally {
    act(() => root.unmount())
    wrapper.remove()
  }
})

it.each([['instructor', true], ['observer', false]] as const)('checks school email settings visibility for a platform owner with the %s role', (role, allowed) => {
  auth.schoolSlug = 'demo'
  auth.user = { role, is_platform_owner: true, is_admin: false }
  const wrapper = document.createElement('div')
  const root = createRoot(wrapper)
  try {
    act(() => root.render(<MemoryRouter><AccountMenu name="QA User" role={role} /></MemoryRouter>))
    act(() => wrapper.querySelector('button')?.click())
    expect(Boolean(wrapper.querySelector('a[href="/admin/settings?tab=sending"]'))).toBe(allowed)
  } finally {
    act(() => root.unmount())
  }
})

it.each([['admin', true], ['instructor', true], ['observer', false]] as const)('offers the weekly review to a platform owner with the %s role', (role, allowed) => {
  auth.schoolSlug = 'demo'
  auth.user = { role, is_platform_owner: true, is_admin: role === 'admin' }
  const wrapper = document.createElement('div')
  const root = createRoot(wrapper)
  try {
    act(() => root.render(<MemoryRouter><AccountMenu name="QA User" role={role} /></MemoryRouter>))
    act(() => wrapper.querySelector('button')?.click())
    expect(Boolean(wrapper.querySelector('a[href="/hint-helper/review"]'))).toBe(allowed)
  } finally {
    act(() => root.unmount())
  }
})

it('keeps the weekly review from anyone but the platform owner', () => {
  auth.schoolSlug = 'demo'
  auth.user = { role: 'admin', is_platform_owner: false, is_admin: true }
  const wrapper = document.createElement('div')
  const root = createRoot(wrapper)
  try {
    act(() => root.render(<MemoryRouter><AccountMenu name="QA User" role="admin" /></MemoryRouter>))
    act(() => wrapper.querySelector('button')?.click())
    expect(wrapper.querySelector('a[href="/hint-helper/review"]')).toBeNull()
  } finally {
    act(() => root.unmount())
  }
})
