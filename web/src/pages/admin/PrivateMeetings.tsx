import { QuietWindowWarning } from '../../components/admin/QuietWindowWarning'
import { useBackLink } from '../../lib/recordOrigin'
import { preservesLegacyViewerTime, resolveClassTimeZone, resolveViewerZone, schoolWallTimeToIso, timeZoneDescriptionWithLabel } from '../../lib/schoolTime'
import { Link, useLocation, useNavigate } from 'react-router-dom'
import { forwardReturnState } from '../../lib/navigationContext'
import { cohortStudentPath, directMessagePath } from '../../lib/routes'
import { useMeetingDestination } from '../../lib/useMeetingDestination'
import { useCallback, useEffect, useMemo, useState } from 'react'
import { CalendarDays, CheckCircle2, ChevronDown, Clock3, ExternalLink, Link2, MessageSquareText, Plus, RefreshCw, Trash2, UserRound, Users, WifiOff } from 'lucide-react'
import { api } from '../../lib/api'
import { formatViewerMeetingTime, isPastLearnerCutoff, partitionMeetingWeeks, slotsForWeek } from '../../lib/privateMeetings'
import { sanitizeUrl } from '../../lib/sanitizeUrl'
import { useAuthContext } from '../../contexts/AuthContext'
import { useConfirm } from '../../contexts/ConfirmContext'
import { useToast } from '../../contexts/ToastContext'
import { AnchorButton, Button, IconButton } from '../../components/ui/Button'
import { Badge } from '../../components/ui/Badge'
import { Avatar } from '../../components/ui/Avatar'
import { FilterChip } from '../../components/ui/Choice'
import { PageHeader } from '../../components/ui/PageHeader'
import { LoadingSpinner } from '../../components/shared/LoadingSpinner'
import { EmptyState } from '../../components/shared/EmptyState'
import type { CohortSummary, PrivateMeetingBooking, StaffContact, StaffMeetingOtherCohort, StaffPrivateMeetingCohort, UserListItem } from '../../types/api'
import { RecordLink } from '../../components/shared/RecordLink'

function asCohortIso(localDateTime: string, zone?: string | null): string | null {
  // The input is wall time in the selected cohort's zone (falling back to school zone).
  return schoolWallTimeToIso(localDateTime, zone)
}

export function StaffPrivateMeetingsRoute() {
  return <StaffPrivateMeetings />
}

export function StaffPrivateMeetings({ cohortId, setupPending = false }: { cohortId?: number; setupPending?: boolean } = {}) {
  const back = useBackLink({ returnTo: '/admin/cohorts', returnLabel: 'Cohorts' })
  const { user } = useAuthContext()
  const navigate = useNavigate()
  const location = useLocation()
  const studentFilter = Number(new URLSearchParams(location.search).get('student_id')) || undefined
  const cohortFilter = Number(new URLSearchParams(location.search).get('cohort_id')) || undefined
  const toast = useToast()
  const confirm = useConfirm()
  const [cohorts, setCohorts] = useState<StaffPrivateMeetingCohort[]>([])
  const [otherCohorts, setOtherCohorts] = useState<StaffMeetingOtherCohort[]>([])
  const [adminContacts, setAdminContacts] = useState<StaffContact[]>([])
  const [allCohorts, setAllCohorts] = useState<CohortSummary[]>([])
  const [instructors, setInstructors] = useState<UserListItem[]>([])
  const [selectedId, setSelectedId] = useState<number | null>(null)
  const [newCohortId, setNewCohortId] = useState('')
  const [newInstructorId, setNewInstructorId] = useState('')
  const [slotStartsAt, setSlotStartsAt] = useState('')
  const [repeatWeeks, setRepeatWeeks] = useState(1)
  const [zoomDrafts, setZoomDrafts] = useState<Record<number, string>>({})
  const [moveDrafts, setMoveDrafts] = useState<Record<number, string>>({})
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState<string | null>(null)
  const destination = useMeetingDestination(loading, cohorts)
  // Past/upcoming split: refreshed on every load and once a minute.
  const [now, setNow] = useState(() => Date.now())

  const load = useCallback(async () => {
    setError(null)
    setNow(Date.now())
    // Only admins enable meetings and choose hosts, so only they need the cohort and staff lists.
    const isAdmin = Boolean(user?.is_admin)
    const [meetingsResult, cohortResult, adminResult, instructorResult] = await Promise.all([
      studentFilter ? api.getStaffPrivateMeetings({ cohort_id: cohortFilter, student_id: studentFilter }) : api.getStaffPrivateMeetings(),
      isAdmin ? api.getCohorts() : Promise.resolve(null),
      isAdmin ? api.getUsers({ role: 'admin' }) : Promise.resolve(null),
      isAdmin ? api.getUsers({ role: 'instructor' }) : Promise.resolve(null),
    ])
    if (meetingsResult.data) {
      setCohorts(meetingsResult.data.cohorts.filter((cohort) => !cohortId || cohort.id === cohortId))
      setOtherCohorts((meetingsResult.data.other_cohorts || []).filter((cohort) => !cohortId || cohort.id === cohortId))
      setAdminContacts(meetingsResult.data.admin_contacts || [])
      setSelectedId((current) => current && meetingsResult.data!.cohorts.some((cohort) => cohort.id === current) ? current : cohortId ?? meetingsResult.data!.cohorts[0]?.id ?? null)
    } else setError(meetingsResult.error || 'Could not load meetings.')
    if (cohortResult?.data) setAllCohorts(cohortResult.data.cohorts.filter((cohort) => !cohortId || cohort.id === cohortId))
    const staff = [...(adminResult?.data?.users || []), ...(instructorResult?.data?.users || [])]
    setInstructors(Array.from(new Map(staff.map((person) => [person.id, person])).values()).filter((person) => !person.archived_at))
    setLoading(false)
  }, [cohortId, user?.is_admin, studentFilter, cohortFilter])

  useEffect(() => { void load() }, [load])
  // Move meetings that end while the page is open into the read-only past list.
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 60_000)
    return () => window.clearInterval(timer)
  }, [])

  const selected = cohorts.find((cohort) => cohort.id === (cohortId ?? destination.cohortId ?? selectedId))
  const slotStart = selected ? asCohortIso(slotStartsAt, selected.timezone) : null
  const unconfigured = useMemo(() => allCohorts.filter((cohort) => !cohorts.some((configured) => configured.id === cohort.id)), [allCohorts, cohorts])

  async function configure(event: React.FormEvent) {
    event.preventDefault()
    const cohortId = Number(newCohortId)
    const instructorId = Number(newInstructorId || user?.id)
    if (!cohortId || !instructorId) return
    setBusy('configure')
    const response = await api.configurePrivateMeetings(cohortId, instructorId)
    setBusy(null)
    if (response.error) return toast.error(response.error)
    toast.success('Meetings are on for this cohort.')
    setNewCohortId('')
    setSelectedId(cohortId)
    await load()
  }

  async function createSlot(event: React.FormEvent) {
    event.preventDefault()
    if (!selected || !slotStartsAt) return
    const iso = asCohortIso(slotStartsAt, selected.timezone)
    if (!iso) return toast.error(`Enter a valid ${timeZoneDescriptionWithLabel(selected.timezone)} date and time.`)
    setBusy('slot')
    const response = await api.createPrivateMeetingSlot(selected.id, iso, repeatWeeks)
    setBusy(null)
    if (response.error) return toast.error(response.error)
    toast.success(repeatWeeks > 1 ? 'Weekly times published.' : 'Time published.')
    setSlotStartsAt('')
    await load()
  }

  async function deleteSlot(slotId: number) {
    const approved = await confirm({ title: 'Remove this available time?', description: 'Students will no longer see this time. Students who already booked it keep their meeting.', confirmLabel: 'Remove time', tone: 'danger' })
    if (!approved) return
    setBusy(`slot-${slotId}`)
    const response = await api.deletePrivateMeetingSlot(slotId)
    setBusy(null)
    if (response.error) return toast.error(response.error)
    toast.success('Time removed.')
    await load()
  }

  async function saveZoom(booking: PrivateMeetingBooking) {
    const zoomUrl = (zoomDrafts[booking.id] ?? booking.zoom_url ?? '').trim()
    if (!/^https:\/\//i.test(zoomUrl)) return toast.error('Enter an HTTPS meeting link for this student.')
    setBusy(`booking-${booking.id}`)
    const response = await api.updateStaffPrivateMeeting(booking.id, { zoom_url: zoomUrl })
    setBusy(null)
    if (response.error) return toast.error(response.error)
    toast.success('Meeting link saved.')
    await load()
  }

  async function moveBooking(booking: PrivateMeetingBooking) {
    const slotId = Number(moveDrafts[booking.id])
    if (!slotId) return
    const approved = await confirm({ title: `Move ${booking.student_name}'s meeting?`, description: 'The student will see the new time on their My meetings page.', confirmLabel: 'Move meeting' })
    if (!approved) return
    setBusy(`booking-${booking.id}`)
    const response = await api.updateStaffPrivateMeeting(booking.id, { slot_id: slotId })
    setBusy(null)
    if (response.error) return toast.error(response.error)
    toast.success('Meeting moved.')
    setMoveDrafts((current) => ({ ...current, [booking.id]: '' }))
    await load()
  }

  async function cancelBooking(booking: PrivateMeetingBooking) {
    const approved = await confirm({ title: `Cancel ${booking.student_name || 'this student'}'s meeting?`, description: 'The student will see that this appointment was canceled and can contact you to arrange another time.', confirmLabel: 'Cancel meeting', tone: 'danger' })
    if (!approved) return
    setBusy(`booking-${booking.id}`)
    const response = await api.updateStaffPrivateMeeting(booking.id, { status: 'canceled' })
    setBusy(null)
    if (response.error) return toast.error(response.error)
    toast.success('Meeting canceled.')
    await load()
  }

  if (loading) return <LoadingSpinner message="Loading meetings..." />
  if (error && cohorts.length === 0) return <EmptyState icon={WifiOff} title="Could not load meetings" description={error} action={<Button onClick={() => { setLoading(true); void load() }}><RefreshCw className="h-4 w-4" />Try again</Button>} />

  const activeBookings = selected ? selected.bookings.filter((booking) => (studentFilter || !['canceled', 'cancelled'].includes(booking.status) || booking.id === destination.bookingId)).sort((a, b) => Date.parse(a.starts_at) - Date.parse(b.starts_at)) : []
  const upcomingBookings = activeBookings.filter((booking) => Date.parse(booking.ends_at) > now)
  const pastBookings = activeBookings.filter((booking) => Date.parse(booking.ends_at) <= now).reverse()
  const classZone = resolveClassTimeZone(selected?.timezone)
  const viewerZone = resolveViewerZone() ?? classZone
  const zoneDescription = preservesLegacyViewerTime(classZone, viewerZone) ? 'Times are entered and shown in' : 'Enter times in'
  const weekGroups = selected ? partitionMeetingWeeks(selected.start_date, selected.weeks, now, selected.timezone) : { current: [], past: [] }

  const renderWeek = (week: number) => {
    if (!selected) return null
    const slots = slotsForWeek(selected.slots, selected.start_date, week, selected.weeks, selected.timezone)
    const bookings = activeBookings.filter((booking) => booking.week_number === week)
    const learnerBookable = slots.filter((slot) => slot.available && !isPastLearnerCutoff(slot.starts_at, selected.reschedule_cutoff_hours)).length
    const pastCutoff = slots.filter((slot) => slot.available && !isPastLearnerCutoff(slot.starts_at, 0) && isPastLearnerCutoff(slot.starts_at, selected.reschedule_cutoff_hours)).length
    return (
      <div key={week} className="min-w-0 rounded-2xl border border-line bg-surface-raised p-4 sm:p-5">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h3 className="text-base font-semibold text-ink">Week {week}</h3>
          <span className="text-xs font-medium tabular-nums text-ink-muted">{bookings.length} booked · {learnerBookable} open to learners{pastCutoff > 0 ? ` · ${pastCutoff} past cutoff` : ''}</span>
        </div>
        <div className="mt-3 space-y-1.5">{slots.length === 0 ? <p className="text-sm text-ink-secondary">No times published.</p> : slots.map((slot) => {
          const past = isPastLearnerCutoff(slot.starts_at, 0)
          const closedToLearners = slot.available && !past && isPastLearnerCutoff(slot.starts_at, selected.reschedule_cutoff_hours)
          return (
            <div key={slot.id} className="flex min-h-12 items-center justify-between gap-2 rounded-xl bg-surface-sunken py-1.5 pl-3 pr-1">
              <div className="min-w-0">
                <p className={`text-sm font-medium tabular-nums ${past || closedToLearners ? 'text-ink-muted' : 'text-ink'}`}>{formatViewerMeetingTime(slot.starts_at, selected.timezone)}</p>
                <p className="text-xs text-ink-muted">{!slot.available ? 'Booked' : past ? 'Past — not booked' : closedToLearners ? `Past the ${selected.reschedule_cutoff_hours}-hour learner cutoff — learners can't book it; you can still move a booking here` : 'Open to learners'}</p>
              </div>
              <IconButton label={`Remove ${formatViewerMeetingTime(slot.starts_at, selected.timezone)}`} size="sm" disabled={!slot.available || busy !== null} onClick={() => void deleteSlot(slot.id)}><Trash2 className="h-4 w-4" /></IconButton>
            </div>
          )
        })}</div>
      </div>
    )
  }

  const renderBooking = (booking: PrivateMeetingBooking, isPast: boolean) => {
    if (!selected) return null
    const canceled = ['canceled', 'cancelled'].includes(booking.status)
    isPast = isPast || canceled
    const moveOptions = slotsForWeek(selected.slots, selected.start_date, booking.week_number, selected.weeks, selected.timezone).filter((slot) => slot.available && slot.instructor_id === selected.instructor_id)
    return (
      <article key={booking.id} id={`booking-${booking.id}`} tabIndex={-1} className={`min-w-0 rounded-2xl border border-line bg-surface-raised p-4 sm:p-5 ${destination.bookingId === booking.id ? 'ring-2 ring-action-primary' : ''}`}>
        <div className="flex flex-wrap items-start justify-between gap-2">
          <div className="flex min-w-0 items-center gap-3">
            <Avatar name={booking.student_name || 'Student'} size="sm" />
            <div className="min-w-0">
              <h3 className="truncate font-semibold text-ink" title={booking.student_name || 'Student'}>{booking.student_id ? <Link className="inline-flex min-h-11 items-center underline underline-offset-4" state={{ returnTo: `/admin/meetings?cohort_id=${booking.cohort_id}&booking_id=${booking.id}&week=${booking.week_number}`, returnLabel: 'Meetings' }} to={`${cohortStudentPath(booking.cohort_id, booking.student_id)}?return_to=${encodeURIComponent(`/admin/meetings?cohort_id=${booking.cohort_id}&booking_id=${booking.id}&week=${booking.week_number}`)}`}>{booking.student_name || 'Student'}</Link> : booking.student_name || 'Student'}</h3>
              <p className="mt-0.5 text-sm tabular-nums text-ink-secondary"><RecordLink record={{ type: 'private_meeting', id: booking.id }} variant="plain" touchTarget returnLabel="Meetings" className="font-normal text-ink-secondary" aria-label={`Meeting details: ${booking.student_name || 'Student'}, week ${booking.week_number}`}>Week {booking.week_number} · {formatViewerMeetingTime(booking.starts_at, selected.timezone)}</RecordLink></p>
            </div>
          </div>
          {isPast
            ? <Badge>{canceled ? 'Canceled' : 'Completed'}</Badge>
            : <Badge tone={booking.zoom_url ? 'success' : 'warning'} icon={booking.zoom_url ? <CheckCircle2 className="h-3.5 w-3.5" aria-hidden="true" /> : <Link2 className="h-3.5 w-3.5" aria-hidden="true" />}>{booking.zoom_url ? 'Link ready' : 'Link needed'}</Badge>}
        </div>
        {!isPast && <>
          <div className="mt-4 flex flex-wrap items-end gap-2">
            <label className="min-w-[13rem] flex-1 text-sm font-semibold text-ink-secondary">Meeting URL<input type="url" inputMode="url" placeholder="https://…" value={zoomDrafts[booking.id] ?? booking.zoom_url ?? ''} onChange={(event) => setZoomDrafts((current) => ({ ...current, [booking.id]: event.target.value }))} className="app-control mt-1 w-full" /></label>
            <Button variant={booking.zoom_url ? 'secondary' : 'primary'} disabled={busy !== null} onClick={() => void saveZoom(booking)}>{busy === `booking-${booking.id}` ? 'Saving...' : 'Save link'}</Button>
            {booking.zoom_url && <AnchorButton href={sanitizeUrl(booking.zoom_url)} target="_blank" rel="noopener noreferrer" aria-label={`Open ${booking.student_name}'s meeting link`} className="w-11 px-0"><ExternalLink className="h-4 w-4" /></AnchorButton>}
          </div>
          {moveOptions.length > 0 && <div className="mt-3 flex flex-wrap items-end gap-2"><label className="min-w-[13rem] flex-1 text-sm font-semibold text-ink-secondary">Move to another time<select value={moveDrafts[booking.id] || ''} onChange={(event) => setMoveDrafts((current) => ({ ...current, [booking.id]: event.target.value }))} className="app-control mt-1 w-full"><option value="">Choose available time</option>{moveOptions.map((slot) => <option key={slot.id} value={slot.id}>{formatViewerMeetingTime(slot.starts_at, selected.timezone)}</option>)}</select></label><Button variant="secondary" disabled={busy !== null || !moveDrafts[booking.id]} onClick={() => void moveBooking(booking)}>Move</Button></div>}
          <div className="mt-3 border-t border-line pt-3"><Button variant="danger" size="sm" disabled={busy !== null} onClick={() => void cancelBooking(booking)}>Cancel meeting</Button></div>
        </>}
      </article>
    )
  }

  return (
    <div className={cohortId ? "space-y-5 border-t border-line pt-6" : "app-page-wide space-y-8"}>
      {!cohortId && !back.fallback && <Link to={back.to} className="app-link mb-4 inline-flex min-h-11 items-center">{back.label}</Link>}
      {cohortId ? <div className="flex flex-wrap items-center justify-between gap-3"><h2 className="text-lg font-bold text-ink">Meetings</h2><Link className="app-link inline-flex min-h-11 items-center text-sm" to={`/admin/meetings?cohort_id=${cohortId}`}>School-wide meetings</Link></div> : <PageHeader eyebrow="Student coaching" title="Meetings" description={`Publish the hours you can teach, then manage each student's weekly one-to-one session. ${zoneDescription} ${timeZoneDescriptionWithLabel(classZone)}.`} actions={<Button variant="secondary" onClick={() => { setLoading(true); void load() }}><RefreshCw className="h-4 w-4" />Refresh</Button>} />}
      {destination.cohortId && !selected && <p role="alert" className="text-ink-secondary">This cohort doesn't have meetings.</p>}
      {destination.bookingId && selected && !selected.bookings.some((booking) => booking.id === destination.bookingId) && <p role="alert" className="text-ink-secondary">This booking is no longer available in this cohort.</p>}
      {error && <p role="alert" className="rounded-xl border border-warning-line bg-warning-soft p-3 text-sm text-warning-ink">{error}</p>}

      {user?.is_admin && !setupPending && unconfigured.length > 0 && (
        cohorts.length > 0 ? (
          <details className="group app-surface overflow-hidden">
            <summary className="flex min-h-12 cursor-pointer list-none items-center justify-between gap-3 px-5 py-3 text-sm font-semibold text-ink transition-colors duration-150 hover:bg-surface-sunken [&::-webkit-details-marker]:hidden">
              <span className="inline-flex items-center gap-2"><Plus className="h-4 w-4 text-ink-muted" aria-hidden="true" />Enable meetings for another cohort</span>
              <ChevronDown className="h-4 w-4 shrink-0 text-ink-muted transition-transform duration-[180ms] group-open:rotate-180" aria-hidden="true" />
            </summary>
            <form onSubmit={(event) => void configure(event)} className="border-t border-line p-5">
              <p className="text-sm text-ink-secondary">Choose the instructor who will host every meeting for this course.</p>
              <div className="mt-4 grid gap-3 sm:grid-cols-[1fr_1fr_auto] sm:items-end">
                <label className="block min-w-0 text-sm font-semibold text-ink-secondary">Cohort<select required value={newCohortId} onChange={(event) => setNewCohortId(event.target.value)} className="app-control mt-1 w-full"><option value="">Select cohort</option>{unconfigured.map((cohort) => <option key={cohort.id} value={cohort.id}>{cohort.name}</option>)}</select></label>
                <label className="block min-w-0 text-sm font-semibold text-ink-secondary">Instructor<select required value={newInstructorId} onChange={(event) => setNewInstructorId(event.target.value)} className="app-control mt-1 w-full"><option value="">Select instructor</option>{instructors.map((person) => <option key={person.id} value={person.id}>{person.full_name || person.email}</option>)}{user && !instructors.some((person) => person.id === user.id) && <option value={user.id}>{user.full_name || user.email} (you)</option>}</select></label>
                <Button type="submit" variant="secondary" disabled={busy !== null || !newCohortId || !newInstructorId}>{busy === 'configure' ? 'Enabling...' : 'Enable'}</Button>
              </div>
            </form>
          </details>
        ) : (
          <form onSubmit={(event) => void configure(event)} className="app-surface p-5">
            <div className="flex items-start gap-3"><div className="rounded-xl bg-surface-sunken p-2 text-ink-secondary"><Plus className="h-5 w-5" /></div><div><h2 className="text-base font-semibold text-ink">Enable meetings for a cohort</h2><p className="mt-1 text-sm text-ink-secondary">Choose the instructor who will host every meeting for this course.</p></div></div>
            <div className="mt-5 grid gap-3 sm:grid-cols-[1fr_1fr_auto] sm:items-end">
              <label className="block min-w-0 text-sm font-semibold text-ink-secondary">Cohort<select required value={newCohortId} onChange={(event) => setNewCohortId(event.target.value)} className="app-control mt-1 w-full"><option value="">Select cohort</option>{unconfigured.map((cohort) => <option key={cohort.id} value={cohort.id}>{cohort.name}</option>)}</select></label>
              <label className="block min-w-0 text-sm font-semibold text-ink-secondary">Instructor<select required value={newInstructorId} onChange={(event) => setNewInstructorId(event.target.value)} className="app-control mt-1 w-full"><option value="">Select instructor</option>{instructors.map((person) => <option key={person.id} value={person.id}>{person.full_name || person.email}</option>)}{user && !instructors.some((person) => person.id === user.id) && <option value={user.id}>{user.full_name || user.email} (you)</option>}</select></label>
              <Button type="submit" variant="secondary" disabled={busy !== null || !newCohortId || !newInstructorId}>{busy === 'configure' ? 'Enabling...' : 'Enable'}</Button>
            </div>
          </form>
        )
      )}

      {cohorts.length === 0 && !user?.is_admin ? <MeetingsWhoToAsk cohorts={otherCohorts} admins={adminContacts} scoped={Boolean(cohortId)} /> : cohorts.length === 0 ? <EmptyState icon={CalendarDays} title={cohortId ? "No meetings in this cohort" : "No cohorts have meetings yet"} description={setupPending ? "Activate Meetings in schedule setup to publish times students can book." : "Enable meetings for a cohort above, then publish times that students can book."} /> : (
        <>
          <div hidden={Boolean(cohortId)} className="flex gap-2 overflow-x-auto pb-1" role="group" aria-label="Choose cohort">
            {cohorts.map((cohort) => <FilterChip key={cohort.id} selected={cohort.id === selected?.id} onClick={() => { setSelectedId(cohort.id); const params = new URLSearchParams(location.search); params.set('cohort_id', String(cohort.id)); params.delete('booking_id'); params.delete('week'); navigate(`/admin/meetings?${params}`, { replace: true, state: forwardReturnState(location.state) }) }} title={cohort.name} className="max-w-[18rem]"><span className="truncate">{cohort.name}</span></FilterChip>)}
          </div>
          {selected && (
            <section className="space-y-6" aria-label={`${selected.name} meetings`}>
              <div className="grid gap-4 lg:grid-cols-[minmax(0,1fr)_minmax(19rem,0.8fr)]">
                <form onSubmit={(event) => void createSlot(event)} className="app-surface p-5">
                  <div className="flex items-start gap-3"><div className="rounded-xl bg-surface-sunken p-2 text-ink-secondary"><Clock3 className="h-5 w-5" /></div><div><h2 className="text-base font-semibold text-ink">Publish an available hour</h2><p className="mt-1 text-sm text-ink-secondary">Publishing a time commits you to it. Cross-check your calendar first.</p></div></div>
                  <div className="mt-5 flex flex-wrap items-end gap-3">
                    <label className="min-w-[15rem] flex-1 text-sm font-semibold text-ink-secondary">Start in {timeZoneDescriptionWithLabel(selected.timezone)}<input required type="datetime-local" value={slotStartsAt} onChange={(event) => setSlotStartsAt(event.target.value)} className="app-control mt-1 w-full" /></label>
                    <label className="text-sm font-semibold text-ink-secondary">Repeat weekly<select value={repeatWeeks} onChange={(event) => setRepeatWeeks(Number(event.target.value))} className="app-control mt-1 w-full"><option value={1}>Once</option><option value={2}>2 weeks</option><option value={3}>3 weeks</option></select></label>
                    <Button type="submit" disabled={busy !== null}>{busy === 'slot' ? 'Publishing...' : 'Publish time'}</Button>
                  </div>
                  <QuietWindowWarning cohortId={selected.id} at={slotStart} meetingSlot repeatWeeks={repeatWeeks}>
                    This meeting time overlaps the quiet window. You can still publish it.
                  </QuietWindowWarning>
                </form>
                <div className="app-surface-muted p-5">
                  <p className="text-xs font-semibold text-ink-muted">Course coverage</p>
                  <h2 className="mt-1 text-lg font-bold text-ink [overflow-wrap:anywhere]"><RecordLink record={{ type: 'cohort', id: selected.id }} variant="plain" touchTarget className="font-bold">{selected.name}</RecordLink></h2>
                  <p className="mt-1 text-sm text-ink-secondary">Instructor: {selected.instructor_name}</p>
                  <div className="mt-4 flex items-center gap-2 text-sm font-semibold tabular-nums text-ink"><Users className="h-4 w-4 text-ink-muted" aria-hidden="true" />{activeBookings.length} bookings across {selected.weeks} weeks</div>
                  <p className="mt-3 text-xs leading-relaxed text-ink-secondary">Meeting links are private to each student's booking. Add each link before its meeting.</p>
                </div>
              </div>

              <div className="space-y-3">
                <h2 className="text-lg font-bold text-ink">Available times</h2>
                {weekGroups.current.length > 0
                  ? <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">{weekGroups.current.map(renderWeek)}</div>
                  : <p className="text-sm text-ink-secondary">All meeting weeks for this course are over.</p>}
                {weekGroups.past.length > 0 && (
                  <details className="group rounded-2xl border border-line bg-surface-raised" data-testid="staff-past-meeting-weeks">
                    <summary className="flex min-h-12 cursor-pointer list-none items-center justify-between gap-3 rounded-2xl px-5 py-3 text-sm font-semibold text-ink-secondary hover:text-ink [&::-webkit-details-marker]:hidden">
                      <span>Past weeks <span className="tabular-nums text-ink-muted">({weekGroups.past.length})</span></span>
                      <ChevronDown className="h-4 w-4 shrink-0 transition-transform duration-[180ms] group-open:rotate-180" aria-hidden="true" />
                    </summary>
                    <div className="grid gap-4 border-t border-line p-4 md:grid-cols-2 xl:grid-cols-3">{weekGroups.past.map(renderWeek)}</div>
                  </details>
                )}
              </div>

              <div className="space-y-4">
                <h2 className="text-lg font-bold text-ink">Student bookings</h2>
                {upcomingBookings.length === 0 ? <p className="rounded-2xl border border-dashed border-line-strong bg-surface-raised p-5 text-sm text-ink-secondary">{activeBookings.length === 0 ? 'No students have booked yet.' : 'No upcoming bookings.'}</p> : (
                  <div className="grid gap-4 xl:grid-cols-2">{upcomingBookings.map((booking) => renderBooking(booking, false))}</div>
                )}
                {pastBookings.length > 0 && (
                  <details className="group rounded-2xl border border-line bg-surface-raised" data-testid="staff-past-bookings">
                    <summary className="flex min-h-12 cursor-pointer list-none items-center justify-between gap-3 rounded-2xl px-5 py-3 text-sm font-semibold text-ink-secondary hover:text-ink [&::-webkit-details-marker]:hidden">
                      <span>Past meetings <span className="tabular-nums text-ink-muted">({pastBookings.length})</span></span>
                      <ChevronDown className="h-4 w-4 shrink-0 transition-transform duration-[180ms] group-open:rotate-180" aria-hidden="true" />
                    </summary>
                    <div className="grid gap-4 border-t border-line p-4 xl:grid-cols-2">{pastBookings.map((booking) => renderBooking(booking, true))}</div>
                  </details>
                )}
              </div>
            </section>
          )}
          {!cohortId && otherCohorts.length > 0 && <MeetingsWhoToAsk cohorts={otherCohorts} admins={adminContacts} scoped={false} alsoHosting />}
        </>
      )}
    </div>
  )
}

const listNames = (names: string[]) => names.length <= 1 ? names.join('') : `${names.slice(0, -1).join(', ')} or ${names.at(-1)}`

/**
 * An instructor's way forward for cohorts they teach but don't host (U-4.10).
 * Hosts are chosen by an admin, so this names the host or the admins and opens
 * a conversation with them, instead of a dead end.
 */
function MeetingsWhoToAsk({ cohorts, admins, scoped, alsoHosting = false }: { cohorts: StaffMeetingOtherCohort[]; admins: StaffContact[]; scoped: boolean; alsoHosting?: boolean }) {
  const adminNames = admins.map((admin) => admin.full_name)
  const askAdmins = adminNames.length ? listNames(adminNames) : 'a school admin'
  if (cohorts.length === 0) {
    return <EmptyState icon={CalendarDays} title={scoped ? 'You don’t host meetings in this cohort' : 'You don’t host any meetings yet'} description={`An admin turns meetings on for a cohort and chooses its host. Ask ${askAdmins} if you should host meetings for one of your cohorts.`} />
  }
  return <section className={scoped ? 'space-y-3' : 'app-surface space-y-4 p-5 sm:p-6'} aria-labelledby="meetings-who-to-ask">
    <div>
      <h2 id="meetings-who-to-ask" className="text-lg font-bold text-ink">{alsoHosting ? 'Your other cohorts' : scoped ? 'You don’t host meetings in this cohort' : 'You don’t host any meetings yet'}</h2>
      <p className="mt-1 text-sm text-ink-secondary">The host publishes times and manages each student’s booking. An admin chooses the host{adminNames.length ? ` (${askAdmins})` : ''}.</p>
    </div>
    <ul className="divide-y divide-line rounded-2xl border border-line bg-surface-raised">
      {cohorts.map((cohort) => <li key={cohort.id} className="flex flex-wrap items-center justify-between gap-3 px-4 py-3">
        <div className="min-w-0">
          <p className="font-semibold text-ink [overflow-wrap:anywhere]"><RecordLink record={{ type: 'cohort', id: cohort.id }} variant="plain" touchTarget>{cohort.name}</RecordLink></p>
          <p className="flex items-center gap-1.5 text-sm text-ink-secondary"><UserRound className="h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />{cohort.host ? `Hosted by ${cohort.host.full_name}` : 'No host yet. Students can’t book until an admin chooses one.'}</p>
        </div>
        <div className="flex flex-wrap gap-2">
          {cohort.host && <MessageButton cohortId={cohort.id} person={cohort.host} />}
          {!cohort.host && admins.map((admin) => <MessageButton key={admin.id} cohortId={cohort.id} person={admin} />)}
        </div>
      </li>)}
    </ul>
  </section>
}

function MessageButton({ cohortId, person }: { cohortId: number; person: StaffContact }) {
  const navigate = useNavigate()
  const toast = useToast()
  const [opening, setOpening] = useState(false)
  async function open() {
    setOpening(true)
    const result = await api.createDirectConversation({ cohort_id: cohortId, user_ids: [person.id] })
    setOpening(false)
    if (result.data) navigate(directMessagePath(result.data.direct_conversation.id))
    else toast.error(result.error || `Could not open a conversation with ${person.full_name}.`)
  }
  return <Button type="button" variant="secondary" size="sm" disabled={opening} onClick={() => void open()}><MessageSquareText className="h-4 w-4" aria-hidden="true" />{opening ? 'Opening…' : `Message ${person.full_name}`}</Button>
}
