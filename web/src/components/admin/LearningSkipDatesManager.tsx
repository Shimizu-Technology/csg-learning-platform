import { LessonTitle } from '../shared/LessonTitle'
import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react'
import { AlertTriangle, CalendarOff, CheckCircle2, Eye, Lock, Plus, RefreshCw, Trash2, Undo2, X } from 'lucide-react'
import { api } from '../../lib/api'
import type {
  LearningSkipDateCohortProjection,
  LearningSkipDateItem,
  LearningSkipDatesIndexResponse,
  LearningSkipDatesPreviewResponse,
} from '../../types/api'
import { Badge } from '../ui/Badge'
import { Button, IconButton } from '../ui/Button'
import { RecordLink } from '../shared/RecordLink'

interface StagedAdd {
  key: string
  skip_on: string
  label: string | null
  cohort_id: number | null
}

function formatSchoolInstant(iso: string, timeZone: string): string {
  try {
    return new Intl.DateTimeFormat('en-US', {
      timeZone,
      month: 'short',
      day: 'numeric',
      year: 'numeric',
      hour: 'numeric',
      minute: '2-digit',
      timeZoneName: 'short',
    }).format(new Date(iso))
  } catch {
    return iso
  }
}

function formatIsoDate(isoDate: string): string {
  const parts = isoDate.split('-').map(Number)
  if (parts.length !== 3 || parts.some((n) => !Number.isFinite(n))) return isoDate
  const date = new Date(Date.UTC(parts[0], parts[1] - 1, parts[2], 12, 0, 0))
  return new Intl.DateTimeFormat('en-US', {
    timeZone: 'UTC',
    weekday: 'short',
    month: 'short',
    day: 'numeric',
    year: 'numeric',
  }).format(date)
}

function plural(count: number, one: string, many = `${one}s`): string {
  return `${count} ${count === 1 ? one : many}`
}

// One vocabulary for every count: a teaching day (a module's release day) and a weekly close. A preview
// counts what moves from the published schedule; a published card counts what differs from the nominal plan.
function movedCounts(cohort: LearningSkipDateCohortProjection) {
  const slots = cohort.modules.flatMap((mod) => mod.slots)
  return {
    days: slots.filter((slot) => slot.changed).length,
    closes: cohort.modules.flatMap((mod) => mod.submission_windows).filter((win) => win.changed).length,
    open: slots.filter((slot) => slot.frozen).length,
  }
}

// The result in the same terms the preview used, not the number of stored schedule rows.
function appliedMessage(summary: LearningSkipDatesPreviewResponse['summary']): string {
  const { changed_slots_count: days, changed_windows_count: closes, affected_cohorts_count: cohorts } = summary
  if (days === 0 && closes === 0) return 'Skip dates saved. No teaching days or weekly closes moved.'
  return `Skip dates applied. ${plural(days, 'teaching day')} and ${plural(closes, 'weekly close')} moved in ${plural(cohorts, 'cohort')}.`
}

function ineligibleLabel(reason: string | null): string {
  if (reason === 'self_paced') return 'Self-paced — personal dates preserved'
  if (reason === 'personal_release') return 'Personal pace — learner dates preserved'
  if (reason === 'alumni') return 'Alumni library — unchanged'
  return 'Not calendar-scheduled'
}

function CohortProjectionCard({
  cohort,
  timeZone,
  isPreview,
}: {
  cohort: LearningSkipDateCohortProjection
  timeZone: string
  isPreview: boolean
}) {
  const moved = movedCounts(cohort)
  const verb = isPreview ? (one: boolean) => (one ? 'moves' : 'move') : () => 'moved'
  return (
    <div className="rounded-2xl border border-line bg-surface-raised p-4 space-y-3">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="min-w-0">
          <h4 className="text-sm font-bold text-ink">
            <RecordLink record={{ type: 'cohort', id: cohort.cohort_id }} variant="plain" touchTarget>
              {cohort.cohort_name}
            </RecordLink>
          </h4>
          <p className="text-xs text-ink-muted">
            {cohort.cohort_start_date ? `Starts ${formatIsoDate(cohort.cohort_start_date)}` : 'No start date'}
            {cohort.cohort_end_date ? ` · Ends ${formatIsoDate(cohort.cohort_end_date)}` : ''}
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-1.5">
          {!cohort.eligible ? (
            <Badge tone="neutral">{ineligibleLabel(cohort.ineligible_reason)}</Badge>
          ) : (
            <>
              {moved.days > 0 && (
                <Badge tone="info">{plural(moved.days, 'teaching day')} {verb(moved.days === 1)}</Badge>
              )}
              {moved.closes > 0 && (
                <Badge tone="info">{plural(moved.closes, 'weekly close')} {verb(moved.closes === 1)}</Badge>
              )}
              {moved.open > 0 && (
                <Badge tone="neutral" icon={<Lock className="h-3 w-3" aria-hidden="true" />}>
                  {plural(moved.open, 'teaching day')} already open
                </Badge>
              )}
              {cohort.conflicts.length > 0 && (
                <Badge tone={cohort.conflicts.some((c) => c.severity === 'blocking') ? 'danger' : 'warning'}>
                  {cohort.conflicts.length} conflict{cohort.conflicts.length === 1 ? '' : 's'}
                </Badge>
              )}
            </>
          )}
        </div>
      </div>

      {cohort.eligible && cohort.modules.length > 0 && (
        <div className="space-y-3">
          {cohort.modules.map((mod) => (
            <div key={mod.module_id} className="rounded-xl border border-line bg-surface-sunken/50 p-3 space-y-2.5">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div>
                  <p className="text-sm font-semibold text-ink">
                    <RecordLink
                      record={{ type: 'module', id: mod.module_id, cohortId: cohort.cohort_id }}
                      variant="plain"
                      className="min-w-11 sm:min-w-0"
                      touchTarget
                    >
                      {mod.module_name}
                    </RecordLink>
                  </p>
                  <p className="text-xs text-ink-secondary">
                    Nominal start anchor: <span className="font-medium text-ink">{formatIsoDate(mod.nominal_start_date)}</span>
                    {mod.effective_first_slot_date && (
                      <>
                        {' · '}Effective first slot:{' '}
                        <span className="font-medium text-ink">{formatIsoDate(mod.effective_first_slot_date)}</span>
                      </>
                    )}
                    {mod.effective_last_slot_date && (
                      <>
                        {' · '}Last slot:{' '}
                        <span className="font-medium text-ink">{formatIsoDate(mod.effective_last_slot_date)}</span>
                      </>
                    )}
                  </p>
                </div>
              </div>

              {mod.slots.length > 0 && (
                <div className="space-y-1.5">
                  <p className="text-xs font-semibold text-ink-muted">Teaching days</p>
                  <div className="divide-y divide-line rounded-xl border border-line bg-surface-raised">
                    {mod.slots.map((slot) => {
                      const slotLessons = mod.lessons.filter((l) => l.release_day === slot.release_day)
                      return (
                        <div
                          key={slot.schedule_item_key}
                          className="flex flex-col gap-1.5 px-3 py-2 text-xs sm:flex-row sm:items-center sm:justify-between"
                        >
                          <div className="min-w-0">
                            <span className="font-semibold text-ink">Day {slot.release_day + 1}</span>
                            {slotLessons.length > 0 && (
                              <span className="ml-2 inline-flex flex-wrap items-center gap-x-2 text-ink-secondary">
                                {slotLessons.map((lesson) => (
                                  <RecordLink
                                    key={lesson.lesson_id}
                                    record={{ type: 'lesson', id: lesson.lesson_id, cohortId: cohort.cohort_id }}
                                    variant="plain"
                                    className="min-w-11 sm:min-w-0"
                                    touchTarget
                                  >
                                    <LessonTitle id={lesson.lesson_id}>{lesson.title}</LessonTitle>
                                  </RecordLink>
                                ))}
                              </span>
                            )}
                          </div>
                          <div className="flex flex-wrap items-center gap-2 tabular-nums">
                            <span className="text-ink-muted">
                              {formatIsoDate(isPreview ? slot.previous_effective_date : slot.nominal_date)}
                            </span>
                            <span aria-hidden="true" className="text-ink-muted">→</span>
                            <span className="font-semibold text-ink">{formatIsoDate(slot.effective_date)}</span>
                            {slot.frozen && <Badge tone="neutral">Frozen</Badge>}
                            {!slot.frozen && slot.changed && <Badge tone="info">Moved</Badge>}
                          </div>
                        </div>
                      )
                    })}
                  </div>
                </div>
              )}

              {mod.submission_windows.length > 0 && (
                <div className="space-y-1.5">
                  <p className="text-xs font-semibold text-ink-muted">Weekly submission closes</p>
                  <div className="divide-y divide-line rounded-xl border border-line bg-surface-raised">
                    {mod.submission_windows.map((win) => (
                      <div
                        key={win.schedule_item_key}
                        className="flex flex-col gap-1.5 px-3 py-2 text-xs sm:flex-row sm:items-center sm:justify-between"
                      >
                        <span className="font-semibold text-ink">Week {win.week_number}</span>
                        <div className="flex flex-wrap items-center gap-2 tabular-nums">
                          <span className="text-ink-muted">
                            {formatSchoolInstant(isPreview ? win.previous_effective_close_at : win.nominal_close_at, timeZone)}
                          </span>
                          <span aria-hidden="true" className="text-ink-muted">→</span>
                          <span className="font-semibold text-ink">{formatSchoolInstant(win.effective_close_at, timeZone)}</span>
                          {win.frozen && <Badge tone="neutral">Frozen</Badge>}
                          {win.shortened && <Badge tone="warning">Shortened</Badge>}
                          {!win.frozen && !win.shortened && win.changed && <Badge tone="info">Moved</Badge>}
                        </div>
                      </div>
                    ))}
                  </div>
                </div>
              )}
            </div>
          ))}
        </div>
      )}
    </div>
  )
}

export function LearningSkipDatesManager({ cohortId }: { cohortId?: number }) {
  const [data, setData] = useState<LearningSkipDatesIndexResponse | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [statusMessage, setStatusMessage] = useState<string | null>(null)

  const [dateInput, setDateInput] = useState('')
  const [labelInput, setLabelInput] = useState('')
  const [stagedAdds, setStagedAdds] = useState<StagedAdd[]>([])
  const [stagedRemoveIds, setStagedRemoveIds] = useState<number[]>([])

  const [preview, setPreview] = useState<LearningSkipDatesPreviewResponse | null>(null)
  const previewRequest = useRef(0)
  const applyingRef = useRef(false)
  const [previewing, setPreviewing] = useState(false)
  const [applying, setApplying] = useState(false)
  const [staleNotice, setStaleNotice] = useState<string | null>(null)
  const [confirmConflicts, setConfirmConflicts] = useState(false)
  const [confirmShortening, setConfirmShortening] = useState(false)

  const load = useCallback(async () => {
    setLoading(true)
    setError(null)
    const result = await api.getLearningSkipDates(cohortId)
    if (result.data) {
      setData(result.data)
    } else {
      setData(null)
      setError(result.error || 'Could not load learning skip dates.')
    }
    setLoading(false)
  }, [cohortId])

  useEffect(() => {
    void load()
  }, [load])

  const resetPreview = () => {
    previewRequest.current += 1
    setPreviewing(false)
    setPreview(null)
    setStaleNotice(null)
    setConfirmConflicts(false)
    setConfirmShortening(false)
  }

  function stageAdd(event: FormEvent) {
    event.preventDefault()
    const trimmedDate = dateInput.trim()
    if (!trimmedDate) return
    const targetCohortId = cohortId ?? null
    const key = `${targetCohortId ?? 'school'}:${trimmedDate}`
    if (stagedAdds.some((item) => item.key === key)) {
      setError(`${trimmedDate} is already staged in this batch.`)
      return
    }
    const existingDuplicate = data?.skip_dates.find(
      (item) =>
        item.skip_on === trimmedDate &&
        item.cohort_id === targetCohortId &&
        (item.id == null || !stagedRemoveIds.includes(item.id)),
    )
    if (existingDuplicate) {
      setError(`${trimmedDate} is already scheduled for this ${targetCohortId ? 'cohort' : 'school'}.`)
      return
    }

    setError(null)
    setStatusMessage(null)
    setStagedAdds((current) => [
      ...current,
      { key, skip_on: trimmedDate, label: labelInput.trim() || null, cohort_id: targetCohortId },
    ])
    setDateInput('')
    setLabelInput('')
    resetPreview()
  }

  function removeStagedAdd(key: string) {
    setStagedAdds((current) => current.filter((item) => item.key !== key))
    resetPreview()
  }

  function toggleRemoveExisting(item: LearningSkipDateItem) {
    if (item.id == null) return
    const id = item.id
    setStagedRemoveIds((current) =>
      current.includes(id) ? current.filter((value) => value !== id) : [...current, id],
    )
    setError(null)
    setStatusMessage(null)
    resetPreview()
  }

  function clearStaged() {
    setStagedAdds([])
    setStagedRemoveIds([])
    setError(null)
    resetPreview()
  }

  async function runPreview() {
    resetPreview()
    const request = previewRequest.current
    setPreviewing(true)
    setError(null)
    setStatusMessage(null)

    const result = await api.previewLearningSkipDates({
      cohort_id: cohortId ?? null,
      add: stagedAdds.map(({ skip_on, label, cohort_id }) => ({ skip_on, label, cohort_id })),
      remove_ids: stagedRemoveIds,
    })

    if (request !== previewRequest.current) return
    setPreviewing(false)
    if (result.data) {
      setPreview(result.data)
    } else {
      setPreview(null)
      setError(result.error || 'Could not preview schedule changes.')
    }
  }

  async function applyChanges() {
    // One apply per reviewed preview, even if the button is pressed twice before it re-renders.
    if (!preview || applyingRef.current) return
    applyingRef.current = true
    const applied = preview.summary
    const submittedAdds = stagedAdds
    const submittedRemovals = new Set(stagedRemoveIds)
    setApplying(true)
    setError(null)
    setStatusMessage(null)
    setStaleNotice(null)

    const result = await api.applyLearningSkipDates({
      cohort_id: cohortId ?? null,
      add: submittedAdds.map(({ skip_on, label, cohort_id }) => ({ skip_on, label, cohort_id })),
      remove_ids: stagedRemoveIds,
      fingerprint: preview.fingerprint,
      cutoff_date: preview.cutoff_date,
      confirm_conflicts: confirmConflicts,
      confirm_shortening: confirmShortening,
    }).finally(() => { applyingRef.current = false })

    setApplying(false)
    if (result.data) {
      setData({
        feature_enabled: result.data.feature_enabled,
        school_time_zone: result.data.school_time_zone,
        today: result.data.today,
        evaluated_at: result.data.applied_at,
        skip_dates: result.data.skip_dates,
        cohorts: result.data.cohorts,
      })
      setStagedAdds((current) => current.filter((item) => !submittedAdds.includes(item)))
      setStagedRemoveIds((current) => current.filter((id) => !submittedRemovals.has(id)))
      resetPreview()
      setStatusMessage(appliedMessage(applied))
      return
    }

    if (result.errorCode === 'stale_preview') {
      resetPreview()
      setStaleNotice('The schedule changed during review. Preview your batch again before applying.')
      return
    }

    setError(result.error || 'Could not apply schedule changes.')
  }

  const hasStagedChanges = stagedAdds.length > 0 || stagedRemoveIds.length > 0
  const daysAlreadyOpen = preview?.cohorts.reduce((total, cohort) => total + movedCounts(cohort).open, 0) ?? 0
  const applyDisabled =
    !preview ||
    applying ||
    !preview.can_apply ||
    (preview.requires_conflict_confirmation && !confirmConflicts) ||
    (preview.requires_shortening_confirmation && !confirmShortening)

  return (
    <section
      className="app-surface space-y-5 p-5 sm:p-6"
      aria-label={cohortId ? 'Cohort skip dates' : 'School holidays and skip dates'}
    >
      <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
        <div className="min-w-0 flex-1 space-y-1">
          <div className="flex flex-wrap items-center gap-2">
            <CalendarOff className="h-5 w-5 text-ink-secondary" aria-hidden="true" />
            <h2 className="text-lg font-bold text-ink">
              {cohortId ? 'Cohort skip dates' : 'School holidays and skip dates'}
            </h2>
            {data && <Badge tone="neutral">{data.school_time_zone}</Badge>}
          </div>
          <p className="text-sm text-ink-secondary">
            {cohortId
              ? 'Add cohort-specific closures on top of school holidays. Duplicate dates across scopes count once.'
              : 'Add school holidays and preview how unreleased teaching days and weekly closes move across eligible cohorts.'}{' '}
            Open releases, fixed learner overrides, Self-paced plans, submissions, live events, and booked Meetings keep their existing dates.
          </p>
        </div>
        <Button size="sm" variant="secondary" disabled={loading} onClick={() => void load()}>
          <RefreshCw className="h-4 w-4" aria-hidden="true" />
          Refresh
        </Button>
      </div>

      {error && (
        <div role="alert" className="flex items-start gap-2.5 rounded-xl border border-danger-line bg-danger-soft p-3.5 text-sm text-danger-ink">
          <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
          <span>{error}</span>
        </div>
      )}

      {statusMessage && (
        <div role="status" className="flex items-start gap-2.5 rounded-xl border border-success-line bg-success-soft p-3.5 text-sm text-success-ink">
          <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
          <span>{statusMessage}</span>
        </div>
      )}

      {loading && <p className="text-sm text-ink-muted">Loading skip dates and schedule projections…</p>}

      {!loading && data && (
        <div className="space-y-6">
          {!data.feature_enabled && (
            <div role="status" className="rounded-xl border border-line bg-surface-sunken px-4 py-3 text-sm text-ink-secondary">
              <strong>Holidays and skip dates is turned off for this school.</strong> Any previously published schedule shifts remain visible below; turn the switch on in School settings to preview or publish new dates.
            </div>
          )}

          {/* Existing skip dates */}
          <div className="space-y-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h3 className="text-sm font-bold text-ink">Scheduled skip dates</h3>
              <span className="text-xs text-ink-muted">
                School calendar today: <span className="font-semibold text-ink">{formatIsoDate(data.today)}</span>
              </span>
            </div>

            {data.skip_dates.length === 0 ? (
              <p className="rounded-xl border border-dashed border-line px-4 py-3 text-sm text-ink-muted">
                No holidays or skip dates scheduled yet.
              </p>
            ) : (
              <ul className="divide-y divide-line rounded-2xl border border-line bg-surface-raised">
                {data.skip_dates.map((item) => {
                  const markedForRemoval = item.id != null && stagedRemoveIds.includes(item.id)
                  const canRemove = data.feature_enabled && (!cohortId || item.cohort_id === cohortId)
                  return (
                    <li
                      key={item.id ?? `${item.scope}-${item.skip_on}`}
                      className={`flex flex-col gap-2 px-4 py-3 sm:flex-row sm:items-center sm:justify-between ${markedForRemoval ? 'bg-danger-soft/40' : ''}`}
                    >
                      <div className="min-w-0 space-y-0.5">
                        <div className="flex flex-wrap items-center gap-2">
                          <span className={`text-sm font-semibold ${markedForRemoval ? 'line-through text-ink-muted' : 'text-ink'}`}>
                            {formatIsoDate(item.skip_on)}
                          </span>
                          <Badge tone={item.scope === 'school' ? 'brand' : 'info'}>
                            {item.scope === 'school' ? 'School holiday' : 'Cohort skip'}
                          </Badge>
                          {markedForRemoval && <Badge tone="danger">Removing</Badge>}
                        </div>
                        {item.label && <p className="text-xs text-ink-secondary">{item.label}</p>}
                      </div>
                      {canRemove && (
                        <Button
                          size="sm"
                          variant={markedForRemoval ? 'secondary' : 'quiet'}
                          onClick={() => toggleRemoveExisting(item)}
                        >
                          {markedForRemoval ? (
                            <>
                              <Undo2 className="h-4 w-4" aria-hidden="true" />
                              Keep date
                            </>
                          ) : (
                            <>
                              <Trash2 className="h-4 w-4" aria-hidden="true" />
                              Remove
                            </>
                          )}
                        </Button>
                      )}
                    </li>
                  )
                })}
              </ul>
            )}
          </div>

          {/* Stage new skip dates (enabled only) */}
          {data.feature_enabled && (
            <div className="space-y-4 rounded-2xl border border-line bg-surface-sunken/50 p-4">
              <form onSubmit={stageAdd} className="grid gap-3 sm:grid-cols-[minmax(0,180px)_minmax(0,1fr)_auto] sm:items-end">
                <label className="block text-sm font-semibold text-ink-secondary">
                  Skip date
                  <input
                    type="date"
                    required
                    min={data.today}
                    value={dateInput}
                    onChange={(event) => setDateInput(event.target.value)}
                    className="app-control mt-1 min-h-11 w-full text-base sm:text-sm"
                  />
                </label>
                <label className="block text-sm font-semibold text-ink-secondary">
                  Label (optional)
                  <input
                    type="text"
                    maxLength={120}
                    placeholder={cohortId ? 'e.g., cohort workshop break' : 'e.g., spring holiday'}
                    value={labelInput}
                    onChange={(event) => setLabelInput(event.target.value)}
                    className="app-control mt-1 min-h-11 w-full text-base sm:text-sm"
                  />
                </label>
                <Button type="submit" variant="secondary">
                  <Plus className="h-4 w-4" aria-hidden="true" />
                  Add to batch
                </Button>
              </form>

              {stagedAdds.length > 0 && (
                <div className="space-y-2 border-t border-line pt-3">
                  <p className="text-xs font-semibold text-ink-muted">Staged additions</p>
                  <div className="flex flex-wrap gap-2">
                    {stagedAdds.map((item) => (
                      <span
                        key={item.key}
                        className="inline-flex items-center gap-1 rounded-xl border border-info-line bg-info-soft pl-3 pr-1 py-0.5 text-xs font-semibold text-info-ink"
                      >
                        <span>
                          {formatIsoDate(item.skip_on)}
                          {item.label ? ` · ${item.label}` : ''}
                        </span>
                        <IconButton
                          label={`Remove staged ${item.skip_on}`}
                          onClick={() => removeStagedAdd(item.key)}
                          className="text-info-ink hover:bg-surface-raised/60 hover:text-info-ink"
                        >
                          <X className="h-4 w-4" aria-hidden="true" />
                        </IconButton>
                      </span>
                    ))}
                  </div>
                </div>
              )}

              <div className="flex flex-wrap items-center gap-2.5 border-t border-line pt-3">
                <Button disabled={previewing || applying} onClick={() => void runPreview()}>
                  <Eye className="h-4 w-4" aria-hidden="true" />
                  {previewing
                    ? 'Calculating impact…'
                    : hasStagedChanges
                      ? 'Preview schedule impact'
                      : 'Review current schedule'}
                </Button>
                {hasStagedChanges && (
                  <Button variant="quiet" disabled={previewing || applying} onClick={clearStaged}>
                    Clear staged changes
                  </Button>
                )}
              </div>
            </div>
          )}

          {staleNotice && (
            <div role="alert" className="rounded-xl border border-warning-line bg-warning-soft p-3.5 text-sm text-warning-ink">
              {staleNotice}
            </div>
          )}

          {/* Impact Preview */}
          {preview && (
            <div className="space-y-4 rounded-2xl border-2 border-line-strong bg-surface-sunken/40 p-4 sm:p-5" aria-label="Schedule impact preview">
              <div className="flex flex-wrap items-start justify-between gap-2">
                <div>
                  <h3 className="text-base font-bold text-ink">Impact preview</h3>
                  <p className="text-xs text-ink-secondary">
                    Evaluated for school date {formatIsoDate(preview.cutoff_date)} ({preview.school_time_zone}). Nothing is saved until you apply.
                  </p>
                </div>
                <div className="flex flex-wrap gap-1.5">
                  <Badge tone="info">{plural(preview.summary.affected_cohorts_count, 'cohort')} affected</Badge>
                  <Badge tone="neutral">
                    {plural(preview.summary.changed_slots_count, 'teaching day')} {preview.summary.changed_slots_count === 1 ? 'moves' : 'move'}
                  </Badge>
                  <Badge tone="neutral">
                    {plural(preview.summary.changed_windows_count, 'weekly close')} {preview.summary.changed_windows_count === 1 ? 'moves' : 'move'}
                  </Badge>
                  {daysAlreadyOpen > 0 && (
                    <Badge tone="neutral">{plural(daysAlreadyOpen, 'teaching day')} already open</Badge>
                  )}
                </div>
              </div>

              {preview.conflicts.length > 0 && (
                <div
                  role="alert"
                  className={`space-y-2.5 rounded-xl border p-4 text-sm ${
                    preview.summary.blocking_conflicts_count > 0
                      ? 'border-danger-line bg-danger-soft text-danger-ink'
                      : 'border-warning-line bg-warning-soft text-warning-ink'
                  }`}
                >
                  <p className="font-bold">
                    {preview.summary.blocking_conflicts_count > 0
                      ? 'Blocking schedule conflicts must be resolved before applying'
                      : 'Conflicts to review before applying'}
                  </p>
                  <ul className="list-disc space-y-1 pl-5 text-xs">
                    {preview.conflicts.map((conflict, idx) => (
                      <li key={`${conflict.code}-${conflict.schedule_item_key ?? idx}-${idx}`}>
                        <RecordLink record={{ type: 'cohort', id: conflict.cohort_id }} variant="inline" className="font-semibold">
                          {conflict.cohort_name}
                        </RecordLink>
                        : {conflict.message}
                      </li>
                    ))}
                  </ul>
                  {preview.requires_conflict_confirmation && (
                    <label className="flex min-h-11 cursor-pointer items-center gap-2.5 pt-1 text-xs font-semibold">
                      <input
                        type="checkbox"
                        className="size-5 shrink-0"
                        checked={confirmConflicts}
                        onChange={(event) => setConfirmConflicts(event.target.checked)}
                      />
                      <span>I have reviewed these conflicts and understand fixed overrides and cohort boundaries remain unchanged.</span>
                    </label>
                  )}
                </div>
              )}

              {preview.shortening_warnings.length > 0 && (
                <div role="alert" className="space-y-2.5 rounded-xl border border-warning-line bg-warning-soft p-4 text-sm text-warning-ink">
                  <p className="font-bold">Visible learner deadlines will shorten</p>
                  <ul className="list-disc space-y-1 pl-5 text-xs">
                    {preview.shortening_warnings.map((warning) => (
                      <li key={`${warning.cohort_id}-${warning.schedule_item_key}`}>
                        <span className="font-semibold">
                          <RecordLink record={{ type: 'cohort', id: warning.cohort_id }} variant="inline">
                            {warning.cohort_name}
                          </RecordLink>
                          {' · '}
                          <RecordLink record={{ type: 'module', id: warning.module_id }} variant="inline">
                            {warning.module_name}
                          </RecordLink>
                          {' '}Week {warning.week_number}:
                        </span>{' '}
                        {formatSchoolInstant(warning.previous_close_at, preview.school_time_zone)} →{' '}
                        {formatSchoolInstant(warning.proposed_close_at, preview.school_time_zone)}
                        {warning.affected_learners_count > 0
                          ? ` (${warning.affected_learners_count} enrolled learner${warning.affected_learners_count === 1 ? '' : 's'})`
                          : ''}
                      </li>
                    ))}
                  </ul>
                  <label className="flex min-h-11 cursor-pointer items-center gap-2.5 pt-1 text-xs font-semibold">
                    <input
                      type="checkbox"
                      className="size-5 shrink-0"
                      checked={confirmShortening}
                      onChange={(event) => setConfirmShortening(event.target.checked)}
                    />
                    <span>I confirm shortening these visible deadlines for learners.</span>
                  </label>
                </div>
              )}

              {/* Kept with the summary and confirmations, above the per-cohort detail, so a long slot list never hides it. */}
              <div className="flex flex-wrap items-center gap-2.5 border-y border-line py-3">
                <Button disabled={applyDisabled} onClick={() => void applyChanges()}>
                  {applying ? 'Applying changes…' : 'Apply schedule changes'}
                </Button>
                <Button variant="secondary" disabled={applying} onClick={resetPreview}>
                  Discard preview
                </Button>
              </div>

              <div className="space-y-3">
                <h4 className="text-sm font-bold text-ink">Details by cohort</h4>
                {preview.cohorts.map((cohort) => (
                  <CohortProjectionCard
                    key={cohort.cohort_id}
                    cohort={cohort}
                    timeZone={preview.school_time_zone}
                    isPreview
                  />
                ))}
              </div>
            </div>
          )}

          {/* Published effective schedules */}
          {!preview && (
            <div className="space-y-3">
              <h3 className="text-sm font-bold text-ink">
                {cohortId ? 'Published effective schedule' : 'Published cohort schedules'}
              </h3>
              {data.cohorts.length === 0 ? (
                <p className="text-sm text-ink-muted">No cohorts found in this school.</p>
              ) : (
                <div className="space-y-3">
                  {data.cohorts.map((cohort) => (
                    <CohortProjectionCard
                      key={cohort.cohort_id}
                      cohort={cohort}
                      timeZone={data.school_time_zone}
                      isPreview={false}
                    />
                  ))}
                </div>
              )}
            </div>
          )}
        </div>
      )}
    </section>
  )
}
