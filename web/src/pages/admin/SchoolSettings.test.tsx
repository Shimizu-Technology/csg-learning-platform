// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { SchoolSettings } from './SchoolSettings'

const auth = vi.hoisted(() => ({ schoolSlug: null as string | null }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ ...auth, user: { is_admin: true } }) }))
vi.mock('../../components/admin/FeatureSettings', () => ({ FeatureSettings: () => <p>School feature settings form</p> }))
vi.mock('../../components/admin/LearningSkipDatesManager', () => ({ LearningSkipDatesManager: () => <p>School holiday schedule</p> }))

it.each([null, 'sample-school'])('opens the available settings content from a Holidays URL (%s)', async (schoolSlug) => {
  auth.schoolSlug = schoolSlug
  const container = document.createElement('div')
  const root = createRoot(container)
  try {
    await act(async () => root.render(<MemoryRouter initialEntries={['/admin/school-settings?tab=holidays']}><SchoolSettings /></MemoryRouter>))
    expect(container.textContent).toContain(schoolSlug ? 'School holiday schedule' : 'School feature settings form')
    const holidaysTab = [...container.querySelectorAll('button')].find((item) => item.textContent === 'Holidays')
    expect(Boolean(holidaysTab)).toBe(Boolean(schoolSlug))
  } finally {
    await act(async () => root.unmount())
    auth.schoolSlug = null
  }
})
