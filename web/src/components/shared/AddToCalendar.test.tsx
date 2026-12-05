// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { expect, it, vi } from 'vitest'
import { ScheduledSessionCalendar } from './AddToCalendar'

vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ schoolSlug: 'demo' }) }))
vi.mock('../../lib/schoolBrand', () => ({
  useSchoolBrand: () => ({ schoolName: 'Demo School', appUrl: 'https://learn.example.test' }),
}))

it.each(['live_class', 'office_hours'])('links the %s Google template beside the download', async (kind) => {
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () => root.render(<ScheduledSessionCalendar path="/dashboard?cohort_id=8" session={{
      id: 42, kind, title: 'Demo session', starts_at: '2027-03-14T00:30:00+10:00', ends_at: '2027-03-14T03:45:00+10:00',
    }} />))
    const download = host.querySelector('button')
    const google = host.querySelector('a')!
    expect(download?.textContent).toBe('Add to calendar')
    expect(download?.nextElementSibling).toBe(google)
    expect(google.textContent).toBe('Add to Google Calendar')
    expect(google.target).toBe('_blank')
    expect(google.rel).toBe('noopener noreferrer')
    expect(google.href).toBe(
      'https://calendar.google.com/calendar/render?action=TEMPLATE&text=Demo%20session%20(Demo%20School)&dates=20270313T143000Z%2F20270313T174500Z&details=Open%20in%20Hafa%20Class%3A%20https%3A%2F%2Flearn.example.test%2Fdashboard%3Fcohort_id%3D8&location=',
    )
  } finally {
    act(() => root.unmount())
  }
})
