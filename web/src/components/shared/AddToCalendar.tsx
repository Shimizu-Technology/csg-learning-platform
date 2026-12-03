import type { ReactNode } from 'react'
import { CalendarPlus } from 'lucide-react'
import { useAuthContext } from '../../contexts/AuthContext'
import { calendarFile, liveClassEvent, type CalendarEvent, type ClassOccurrence } from '../../lib/calendarEvent'
import { useSchoolBrand } from '../../lib/schoolBrand'
import { Button } from '../ui/Button'

export function AddToCalendar({ event, className = 'mt-2' }: { event: CalendarEvent | null; className?: string }) {
  const { schoolSlug } = useAuthContext()
  const brand = useSchoolBrand()
  if (!schoolSlug || !event) return null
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
  return <Button type="button" variant="secondary" onClick={download} className={className}><CalendarPlus className="h-4 w-4" aria-hidden="true" />Add to calendar</Button>
}

export function LiveClassCalendar({ session, path, children, buttonClassName }: { session: ClassOccurrence; path: string; children?: ReactNode; buttonClassName?: string }) {
  const { schoolSlug } = useAuthContext()
  const event = liveClassEvent(session, path)
  if (!schoolSlug || !event) return children ?? null
  const control = <AddToCalendar event={event} className={buttonClassName} />
  return children ? <div>{children}{control}</div> : control
}
