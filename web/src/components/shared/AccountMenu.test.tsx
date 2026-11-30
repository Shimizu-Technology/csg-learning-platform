// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, expect, it, vi } from 'vitest'
import { AccountMenu } from './AccountMenu'

const auth = vi.hoisted(() => ({ schools: undefined as Array<{ slug: string }> | undefined }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => auth }))
vi.mock('@clerk/clerk-react', () => ({
  useClerk: () => ({ signOut: vi.fn(), openUserProfile: vi.fn() }),
  useUser: () => ({ user: null }),
}))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ error: vi.fn() }) }))
vi.mock('../../lib/theme', () => ({ useTheme: () => ({ theme: 'light', preference: 'system', setPreference: vi.fn() }) }))

afterEach(() => { auth.schools = undefined })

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
