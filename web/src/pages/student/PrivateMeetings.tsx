import { AddToCalendar } from '../../components/shared/AddToCalendar'
import { preservesLegacyViewerTime, resolveTimeZone, resolveViewerZone, timeZoneDescriptionWithLabel } from '../../lib/schoolTime'
import { useMeetingDestination } from '../../lib/useMeetingDestination'
import { useCallback, useEffect, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { CalendarDays, ChevronDown, Clock3, ExternalLink, MessageCircle, RefreshCw, Video, WifiOff } from 'lucide-react'
import { api } from '../../lib/api'
import { brand } from '../../lib/brand'
import { cancelConsequence, currentBookingForWeek, formatViewerMeetingTime, meetingDurationMinutes, isWeekBookingClosed, partitionMeetingWeeks, slotsForWeek } from '../../lib/privateMeetings'
import { sanitizeUrl } from '../../lib/sanitizeUrl'
import { useToast } from '../../contexts/ToastContext'
import { useConfirm } from '../../contexts/ConfirmContext'
import { AnchorButton, Button, LinkButton } from '../../components/ui/Button'
import { TextButton } from '../../components/ui/Choice'
import { Badge } from '../../components/ui/Badge'
import { PageHeader } from '../../components/ui/PageHeader'
import { EmptyState } from '../../components/shared/EmptyState'
import { LoadingSpinner } from '../../components/shared/LoadingSpinner'
import type { PrivateMeetingBooking, PrivateMeetingCohort, PrivateMeetingSlot } from '../../types/api'
import { conversationPath } from '../../lib/routes'
import { RecordLink } from '../../components/shared/RecordLink'

function messageContactId(cohort: PrivateMeetingCohort): number | null {
  return cohort.message_instructor_id === undefined ? (cohort.instructor_id ?? null) : cohort.message_instructor_id
}

function messageContactName(cohort: PrivateMeetingCohort): string {
  return cohort.message_instructor_name || cohort.instructor_name
}

export function PrivateMeetings() {
  const toast = useToast()
  const confirm = useConfirm()
  const [cohorts, setCohorts] = useState<PrivateMeetingCohort[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [busyId, setBusyId] = useState<number | null>(null)
  const [changingBookingId, setChangingBookingId] = useState<number | null>(null)
  const [choosingInstructor, setChoosingInstructor] = useState(false)
  const [openingMessages, setOpeningMessages] = useState(false)
  const navigate = useNavigate()
  const destination = useMeetingDestination(loading, cohorts)

  const matchingCohorts = cohorts.filter(entry => (!destination.cohortId || entry.id === destination.cohortId) && (!destination.instructorId || entry.instructor_id === destination.instructorId))
  const messageableCohorts = matchingCohorts.filter(entry => messageContactId(entry) !== null)
  const hasMessageableContact = messageableCohorts.length > 0

  const load = useCallback(async () => {
    setError(null)
    const response = await api.getPrivateMeetings()
    if (response.data) setCohorts(response.data.cohorts)
    else setError(response.error || 'Could not load your meetings.')
    setLoading(false)
  }, [])

  useEffect(() => { void load() }, [load])

  // Opens (or creates) a direct conversation with a contact the learner is
  // allowed to message (meeting host if permitted, otherwise support instructor).
  async function messageInstructor(target?: PrivateMeetingCohort) {
    if (openingMessages) return
    if (!target && messageableCohorts.length > 1) { setChoosingInstructor(true); return }
    const cohort = target ?? messageableCohorts[0]
    setChoosingInstructor(false)
    const contactId = cohort ? messageContactId(cohort) : null
    if (!cohort || !contactId) return
    const contactName = messageContactName(cohort)
    setOpeningMessages(true)
    const response = await api.createDirectConversation({ cohort_id: cohort.id, user_ids: [contactId] })
    setOpeningMessages(false)
    const conversationId = response.data?.direct_conversation?.id
    if (!conversationId) {
      toast.error(`We couldn't open your conversation with ${contactName}. Please try again or contact ${brand.schoolAbbreviation} at ${brand.supportEmail}.`)
      return
    }
    navigate(conversationPath({ type: 'dm', id: conversationId }))
  }

  async function selectSlot(slot: PrivateMeetingSlot, timezone?: string | null, bookingId?: number) {
    const approved = await confirm({
      title: bookingId ? 'Move your meeting?' : 'Book this meeting?',
      description: `${formatViewerMeetingTime(slot.starts_at, timezone, slot)} · ${meetingDurationMinutes(slot)} minutes with ${slot.instructor_name}. ${bookingId ? 'This uses your schedule change for this week.' : 'This reserves the time for you.'}`,
      confirmLabel: bookingId ? 'Move meeting' : 'Book meeting',
      cancelLabel: 'Go back',
      icon: 'calendar',
    })
    if (!approved) return
    setBusyId(slot.id)
    const response = bookingId
      ? await api.reschedulePrivateMeeting(bookingId, slot.id)
      : await api.bookPrivateMeeting(slot.id)
    setBusyId(null)
    if (response.error) {
      toast.error(response.error || 'That time is no longer available. Please choose another.')
      await load()
      return
    }
    setChangingBookingId(null)
    toast.success(bookingId ? 'Your meeting was moved.' : 'Your meeting is booked.')
    await load()
  }

  async function cancelBooking(booking: PrivateMeetingBooking, maxChanges: number, timezone?: string | null, bookingEnabled = true) {
    const bookingId = booking.id
    const approved = await confirm({
      title: 'Cancel this meeting?',
      description: `${formatViewerMeetingTime(booking.starts_at, timezone, booking)} will be released for someone else.`,
      note: bookingEnabled
        ? cancelConsequence(booking.week_number, booking.reschedule_count, maxChanges)
        : 'New bookings are currently turned off for this course, so you will not be able to book another time after canceling.',
      confirmLabel: 'Cancel meeting',
      cancelLabel: 'Keep meeting',
      tone: 'danger',
    })
    if (!approved) return
    setBusyId(bookingId)
    const response = await api.cancelPrivateMeeting(bookingId)
    setBusyId(null)
    if (response.error) {
      toast.error(response.error || 'Could not cancel the meeting.')
      return
    }
    setChangingBookingId(null)
    toast.success('Your meeting was canceled.')
    await load()
  }

  if (loading) return <LoadingSpinner message="Loading your meetings..." />
  if (error && cohorts.length === 0) return <EmptyState headingLevel={1} icon={WifiOff} title="Could not load your meetings" description={error} action={<Button onClick={() => { setLoading(true); void load() }}><RefreshCw className="h-4 w-4" />Try again</Button>} />

  const hasMatchingCohorts = matchingCohorts.length > 0
  const anyBookingEnabled = matchingCohorts.some((entry) => entry.booking_enabled !== false)
  const cohortZones = Array.from(new Set(matchingCohorts.map((entry) => resolveTimeZone(entry.timezone))))
  const viewerZone = resolveViewerZone()
  const describeZone = (zone: string, entries: PrivateMeetingCohort[]) => {
    const hasOtherClock = entries.flatMap((cohort) => [...cohort.slots, ...cohort.bookings]).some((meeting) =>
      meeting.instructor_time_zone && !preservesLegacyViewerTime(meeting.instructor_time_zone, viewerZone),
    )
    return `${!hasOtherClock && preservesLegacyViewerTime(zone, viewerZone) ? 'All times are' : 'Class time is'} ${timeZoneDescriptionWithLabel(zone)}`
  }
  const headerZoneDescription = cohortZones.length === 1
    ? `${describeZone(cohortZones[0], matchingCohorts)}.`
    : cohortZones.length > 1
      ? 'Each course lists its own time zone.'
      : `All times are ${timeZoneDescriptionWithLabel()}.`

  return (
    <div className="app-page-wide space-y-8">
      <PageHeader
        eyebrow="Time just for you"
        title="My meetings"
        description={hasMatchingCohorts ? (anyBookingEnabled ? `Choose one meeting for each course week. ${headerZoneDescription}` : `Your scheduled one-to-one meetings. ${headerZoneDescription}`) : 'Weekly one-to-one coaching sessions for eligible courses.'}
        actions={hasMatchingCohorts && hasMessageableContact && <Button variant="secondary" onClick={() => void messageInstructor()} disabled={openingMessages}><MessageCircle className="h-4 w-4" aria-hidden="true" />{openingMessages ? 'Opening…' : 'Message your instructor'}</Button>}
      />

      {choosingInstructor && !destination.cohortId && <div role="group" aria-label="Choose your course instructor" className="flex flex-wrap gap-3">{messageableCohorts.map((cohort) => <Button key={cohort.id} variant="secondary" onClick={() => void messageInstructor(cohort)}>{cohort.name} · {messageContactName(cohort)}</Button>)}</div>}
      {hasMatchingCohorts && destination.bookingId && !cohorts.some((cohort) => cohort.id === destination.cohortId && cohort.bookings.some((booking) => booking.id === destination.bookingId)) && <p role="alert" className="text-ink-secondary">This booking is no longer available in this cohort.</p>}
      {error && <p role="alert" className="rounded-xl border border-warning-line bg-warning-soft p-3 text-sm text-warning-ink">{error}</p>}

      {!hasMatchingCohorts ? (
        destination.instructorId ? (
          <div role="alert">
            <EmptyState
              icon={CalendarDays}
              title="This instructor does not offer meetings in this cohort."
              description="If you expected one-to-one meetings with this instructor, check Messages or return to Today."
              action={
                <div className="flex flex-wrap justify-center gap-2">
                  <LinkButton variant="secondary" to="/messages">Open Messages</LinkButton>
                  <LinkButton variant="quiet" to="/dashboard">Back to Today</LinkButton>
                </div>
              }
            />
          </div>
        ) : destination.cohortId ? (
          <div role="alert">
            <EmptyState
              icon={CalendarDays}
              title="This cohort doesn't offer meetings"
              description={
                cohorts.length > 0
                  ? "One-to-one meetings aren't enabled for this course, or your enrollment isn't active for scheduling. You can still view meetings for your other courses."
                  : "One-to-one meetings aren't currently enabled for this course. If you expected meetings, message your instructor from Messages."
              }
              action={
                <div className="flex flex-wrap justify-center gap-2">
                  {cohorts.length > 0 ? (
                    <LinkButton variant="secondary" to="/meetings">View meetings for your other courses</LinkButton>
                  ) : (
                    <LinkButton variant="secondary" to="/messages">Open Messages</LinkButton>
                  )}
                  <LinkButton variant="quiet" to="/dashboard">Back to Today</LinkButton>
                </div>
              }
            />
          </div>
        ) : (
          <EmptyState
            icon={CalendarDays}
            title="No meetings available"
            description="None of your active courses currently offer one-to-one meetings. If you expected meetings, check Messages or return to Today."
            action={
              <div className="flex flex-wrap justify-center gap-2">
                <LinkButton variant="secondary" to="/messages">Open Messages</LinkButton>
                <LinkButton variant="quiet" to="/dashboard">Back to Today</LinkButton>
              </div>
            }
          />
        )
      ) : matchingCohorts.map((cohort) => {
        const bookingEnabled = cohort.booking_enabled !== false
        const confirmedCount = cohort.bookings.filter((item) => !['canceled', 'cancelled'].includes(item.status) && Date.parse(item.ends_at) > Date.now()).length
        return (
        <section key={cohort.id} aria-labelledby={`meeting-cohort-${cohort.id}`} className="space-y-4">
          <div className="flex flex-wrap items-end justify-between gap-3 border-b border-line pb-4">
            <div className="min-w-0">
              <p className="text-xs font-semibold text-ink-muted">Private coaching</p>
              <h2 id={`meeting-cohort-${cohort.id}`} className="mt-1 text-xl font-bold tracking-tight text-ink [overflow-wrap:anywhere]"><RecordLink record={{ type: 'cohort', id: cohort.id }} variant="plain" touchTarget className="font-bold">{cohort.name}</RecordLink></h2>
              <p className="mt-1 text-sm text-ink-secondary">{cohort.duration_minutes ? `${cohort.duration_minutes}-minute one-to-one meeting` : 'One-to-one meeting'} with {cohort.instructor_name}{cohortZones.length > 1 ? ` · ${describeZone(resolveTimeZone(cohort.timezone), [cohort])}` : ''}</p>
            </div>
            <Badge className="tabular-nums">
              {bookingEnabled
                ? `${cohort.weeks} ${cohort.weeks === 1 ? 'weekly meeting' : 'weekly meetings'}`
                : `${confirmedCount === 1 ? 'Existing booking' : 'Existing bookings'}`}
            </Badge>
          </div>
          {(() => {
            const { current: rawCurrent, past: rawPast } = partitionMeetingWeeks(cohort.start_date, cohort.weeks, Date.now(), cohort.timezone)
            const hasVisibleBooking = (week: number) => Boolean(
              currentBookingForWeek(cohort.bookings, week) ||
              cohort.bookings.some((item) => item.id === destination.bookingId && item.week_number === week)
            )
            const current = bookingEnabled ? rawCurrent : rawCurrent.filter(hasVisibleBooking)
            const past = bookingEnabled ? rawPast : rawPast.filter(hasVisibleBooking)
            const renderWeek = (week: number) => {
              const targetBooking = cohort.bookings.find((item) => item.id === destination.bookingId && item.week_number === week)
              const booking = currentBookingForWeek(cohort.bookings, week)
              const cutoff = cohort.reschedule_cutoff_hours * 60 * 60 * 1000
              const available = bookingEnabled ? slotsForWeek(cohort.slots, cohort.start_date, week, cohort.weeks, cohort.timezone).filter((slot) => slot.available && Date.parse(slot.starts_at) > Date.now() + cutoff) : []
              const changing = bookingEnabled && booking?.id === changingBookingId
              const beforeCutoff = booking && Date.parse(booking.starts_at) > Date.now() + cutoff
              const canReschedule = bookingEnabled && beforeCutoff && booking.reschedule_count < cohort.max_student_changes
              const canBook = bookingEnabled && cohort.bookable_week_numbers.includes(week)
              const weekClosed = isWeekBookingClosed(cohort.start_date, week, cohort.reschedule_cutoff_hours, Date.now(), cohort.timezone)
              const canceled = Boolean(booking && ['canceled', 'cancelled'].includes(booking.status))
              const meetingOver = booking ? canceled || Date.parse(booking.ends_at) <= Date.now() : false
              const cohortCanMessage = messageContactId(cohort) !== null
              const helpFallback = `Contact ${brand.schoolAbbreviation} at ${brand.supportEmail}`
              return (
                <article key={week} id={`meeting-${cohort.id}-${week}`} tabIndex={-1} data-booked={booking ? 'true' : undefined} className={`min-w-0 rounded-2xl border p-5 ${destination.cohortId === cohort.id && destination.week === week ? 'ring-2 ring-action-primary' : ''} ${booking ? 'border-line bg-surface-raised shadow-raised' : 'border-line bg-surface-raised'}`}>
                  {targetBooking && <p className="mb-3 text-sm font-semibold text-ink-secondary">Booking {targetBooking.id} · {targetBooking.status === 'canceled' ? 'Canceled' : 'From your update'} · {formatViewerMeetingTime(targetBooking.starts_at, cohort.timezone, targetBooking)}</p>}
                  <div className="flex items-center justify-between gap-3">
                    <h3 className="min-w-0 text-base font-bold text-ink">Week {week}</h3>
                    <Badge tone={booking && !meetingOver ? 'success' : 'neutral'}>{booking ? (canceled ? 'Canceled' : meetingOver ? 'Completed' : 'Booked') : weekClosed ? 'Booking closed' : 'To schedule'}</Badge>
                  </div>

                  {booking && (
                    <div className="mt-5 space-y-3">
                      <div className="flex items-start gap-3">
                        <Clock3 className="mt-0.5 h-5 w-5 shrink-0 text-ink-muted" aria-hidden="true" />
                        <div className="min-w-0">
                          <p className="font-semibold leading-snug text-ink tabular-nums">{formatViewerMeetingTime(booking.starts_at, cohort.timezone, booking)}</p>
                          <p className="mt-1 text-sm text-ink-secondary">{meetingDurationMinutes(booking)} minutes with {booking.instructor_name}</p>
                        </div>
                      </div>
                      {!meetingOver && <AddToCalendar event={{
                        kind: 'meeting', id: booking.id, title: `1:1 meeting with ${booking.instructor_name}`,
                        startsAt: booking.starts_at, endsAt: booking.ends_at,
                        path: `/meetings?cohort_id=${cohort.id}&booking_id=${booking.id}`,
                      }} />}
                      {meetingOver ? null : booking.zoom_url ? (
                        <AnchorButton variant="primary" href={sanitizeUrl(booking.zoom_url)} target="_blank" rel="noopener noreferrer"><Video className="h-4 w-4" aria-hidden="true" />Join meeting<ExternalLink className="h-3.5 w-3.5" aria-hidden="true" /></AnchorButton>
                      ) : <p className="rounded-xl bg-warning-soft px-3 py-2 text-sm text-warning-ink">Your meeting link is being prepared. It will appear here before the meeting.</p>}
                      <div className="flex flex-wrap gap-2 pt-1">
                        {canReschedule && <Button variant="secondary" disabled={busyId !== null} onClick={() => setChangingBookingId(changing ? null : booking.id)}>{changing ? 'Keep current time' : 'Reschedule'}</Button>}
                        {beforeCutoff && <Button variant="danger" disabled={busyId !== null} onClick={() => void cancelBooking(booking, cohort.max_student_changes, cohort.timezone, bookingEnabled)}>Cancel meeting</Button>}
                      </div>
                    </div>
                  )}

                  {(!booking || changing) && bookingEnabled && (
                    <div className="mt-5">
                      <p className="mb-3 text-sm font-semibold text-ink-secondary tabular-nums">{changing ? 'Choose a new time' : weekClosed ? 'Scheduling help' : canBook ? (available.length > 0 ? `${available.length} ${available.length === 1 ? 'time' : 'times'} available` : 'Available times') : 'Scheduling help'}</p>
                      {weekClosed && !changing ? (
                        <p className="text-sm leading-relaxed text-ink-secondary">
                          Booking for Week {week} has closed. {cohortCanMessage ? <><TextButton onClick={() => void messageInstructor(cohort)} disabled={openingMessages}>Message your instructor</TextButton> if you still need a meeting.</> : `${helpFallback} if you still need a meeting.`}
                        </p>
                      ) : !booking && !canBook ? (
                        <p className="text-sm leading-relaxed text-ink-secondary">
                          You have used your schedule change for Week {week}. {cohortCanMessage ? <><TextButton onClick={() => void messageInstructor(cohort)} disabled={openingMessages}>Message your instructor</TextButton> to arrange another time.</> : `${helpFallback} to arrange another time.`}
                        </p>
                      ) : available.length === 0 ? (
                        <p className="text-sm leading-relaxed text-ink-secondary">
                          No times are open for Week {week} yet. {cohortCanMessage ? <><TextButton onClick={() => void messageInstructor(cohort)} disabled={openingMessages}>Message your instructor</TextButton> if you need help.</> : `${helpFallback} if you need help.`}
                        </p>
                      ) : (
                        <div data-testid="meeting-slot-list" className="space-y-2 lg:max-h-80 lg:overflow-y-auto lg:pr-1">
                          {available.map((slot) => {
                            return (
                              <button key={slot.id} type="button" disabled={busyId !== null} onClick={() => void selectSlot(slot, cohort.timezone, changing ? booking?.id : undefined)} className="pressable flex min-h-12 w-full items-center justify-between gap-2 rounded-xl border border-line bg-surface-sunken px-3 py-2 text-left text-sm font-medium text-ink hover:border-line-control hover:bg-surface-raised disabled:opacity-50">
                                <span className="min-w-0 tabular-nums">
                                  <span className="block">{formatViewerMeetingTime(slot.starts_at, cohort.timezone, slot)}</span>
                                </span>
                                <span className="inline-flex shrink-0 items-center gap-1 text-xs font-semibold text-ink-secondary">Book<CalendarDays className="h-4 w-4 text-ink-muted" aria-hidden="true" /></span>
                              </button>
                            )
                          })}
                        </div>
                      )}
                    </div>
                  )}
                </article>
              )
            }
            return (
              <>
                {current.length > 0
                  ? <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">{current.map(renderWeek)}</div>
                  : <p className="text-sm text-ink-secondary">All meeting weeks for this course are over.</p>}
                {past.length > 0 && (
                  <details className="group rounded-2xl border border-line bg-surface-raised" data-testid="past-meeting-weeks">
                    <summary className="flex min-h-12 cursor-pointer list-none items-center justify-between gap-3 rounded-2xl px-5 py-3 text-sm font-semibold text-ink-secondary hover:text-ink [&::-webkit-details-marker]:hidden">
                      <span>Past weeks <span className="tabular-nums text-ink-muted">({past.length})</span></span>
                      <ChevronDown className="h-4 w-4 shrink-0 transition-transform duration-[180ms] group-open:rotate-180" aria-hidden="true" />
                    </summary>
                    <div className="grid gap-4 border-t border-line p-4 md:grid-cols-2 xl:grid-cols-3">{past.map(renderWeek)}</div>
                  </details>
                )}
              </>
            )
          })()}
          <p className="text-sm leading-relaxed text-ink-secondary">
            {bookingEnabled
              ? `Changes close ${cohort.reschedule_cutoff_hours} ${cohort.reschedule_cutoff_hours === 1 ? 'hour' : 'hours'} before a meeting. You can reschedule or cancel and rebook up to ${cohort.max_student_changes} ${cohort.max_student_changes === 1 ? 'time' : 'times'}. You can still cancel after using a change, but ask your instructor to arrange another time.`
              : `New bookings are currently turned off for this course. Changes close ${cohort.reschedule_cutoff_hours} ${cohort.reschedule_cutoff_hours === 1 ? 'hour' : 'hours'} before a meeting. You can still join or cancel your scheduled meeting.`}
          </p>
        </section>
        )
      })}
      {hasMatchingCohorts && (
        hasMessageableContact
          ? <p className="text-sm leading-relaxed text-ink-secondary">Need a different time? <TextButton onClick={() => void messageInstructor()} disabled={openingMessages}>Message your instructor</TextButton>.</p>
          : <p className="text-sm leading-relaxed text-ink-secondary">Need a different time? Contact {brand.schoolAbbreviation} at {brand.supportEmail} for scheduling help.</p>
      )}
    </div>
  )
}
