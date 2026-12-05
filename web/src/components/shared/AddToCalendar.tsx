import type { ReactNode } from 'react'
import { CalendarPlus } from 'lucide-react'
import { useAuthContext } from '../../contexts/AuthContext'
import { calendarFile, googleCalendarUrl, scheduledSessionEvent, type CalendarEvent, type ClassOccurrence } from '../../lib/calendarEvent'
import { useSchoolBrand } from '../../lib/schoolBrand'
import { AnchorButton, Button } from '../ui/Button'

export function AddToCalendar({ event, className = 'mt-2' }: { event: CalendarEvent | null; className?: string }) {
  const { schoolSlug } = useAuthContext()
  const brand = useSchoolBrand()
  if (!schoolSlug || !event) return null
  const googleUrl = googleCalendarUrl(event, brand.schoolName, brand.appUrl)
  function download() {
    if (!event || !schoolSlug) return
    const file = calendarFile(event, { slug: schoolSlug, name: brand.schoolName }, brand.appUrl)
    if (!file) return
    const url = URL.createObjectURL(new Blob([file.content], { type: 'text/calendar;charset=utf-8' }))
    const link = document.createElement('a')
    link.href = url
    link.download = file.filename
    link.click()
    window.setTimeout(() => URL.revokeObjectURL(url), 1000)
  }
  return (
    <div className={`flex min-w-0 max-w-full flex-wrap gap-2 ${className}`}>
      <Button variant="secondary" onClick={download} className="min-w-0 max-w-full">
        <CalendarPlus className="h-4 w-4 shrink-0" aria-hidden="true" />
        <span className="min-w-0 [overflow-wrap:anywhere]">Add to calendar</span>
      </Button>
      {googleUrl && (
        <AnchorButton href={googleUrl} target="_blank" rel="noopener noreferrer" className="min-w-0 max-w-full text-center">
          <CalendarPlus className="h-4 w-4 shrink-0" aria-hidden="true" />
          <span className="min-w-0 [overflow-wrap:anywhere]">Add to Google Calendar</span>
        </AnchorButton>
      )}
    </div>
  )
}

export function ScheduledSessionCalendar({ session, path, children, buttonClassName }: { session: ClassOccurrence; path: string; children?: ReactNode; buttonClassName?: string }) {
  const { schoolSlug } = useAuthContext()
  const event = scheduledSessionEvent(session, path)
  if (!schoolSlug || !event) return children ?? null
  const control = <AddToCalendar event={event} className={buttonClassName} />
  return children ? <div>{children}{control}</div> : control
}
