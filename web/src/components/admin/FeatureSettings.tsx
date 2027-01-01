import { useAuthContext } from '../../contexts/AuthContext'
import { useEffect, useState } from 'react'
import { Link, useInRouterContext } from 'react-router-dom'
import { CalendarDays, History, Settings2 } from 'lucide-react'
import { api, type FeatureSettingsData } from '../../lib/api'
import type { AttendanceSettings } from '../../types/attendance'
import type { CohortSummary } from '../../types/api'
import { humanize } from '../../lib/glossary'
import { Badge, type BadgeTone } from '../ui/Badge'
import { Button } from '../ui/Button'
import { Modal } from '../shared/Modal'
import { ReviewResponseSettings } from './ReviewResponseSettings'

// A cohort gets these only by turning them on itself (FeatureSwitches::COHORT_OPT_IN).
export const COHORT_OPT_IN_SWITCHES = new Set([
  'github_app',
  'github_webhooks',
  'github_reconciliation',
  'github_issue_delivery_v2',
  'github_grade_suggestions',
  'self_paced_peer_space',
  'learner_nudges',
  'certificates',
  'grade_progress_csv',
])

// School-only switches cannot be overridden per cohort and require an activated school.
export const SCHOOL_ONLY_SWITCHES = new Set(['public_recording_links', 'class_templates', 'learning_skip_dates', 'calendar_subscriptions'])

// Keep in sync with the rollout gates in FeatureSwitches::OWNER_ENABLE_ONLY.
const OWNER_ENABLE_ONLY_SWITCHES = new Set(['public_recording_links', 'calendar_subscriptions', 'class_templates', 'learning_skip_dates'])
// Switches the signed-in session reads from schoolFeatures; refresh it after they change.
const SESSION_SWITCHES = ['public_recording_links', 'class_templates', 'calendar_subscriptions'] as const

type PausedCalendarLinksChoice = 'restore' | 'revoke'

export interface FeatureSwitchInfo {
  label: string
  description: string
}

export const FEATURE_SWITCH_GROUPS: Array<{
  title: string
  description: string
  keys: string[]
}> = [
  {
    title: 'Sessions and recordings',
    description: 'Live meetings, office hours, and recorded class replays.',
    keys: ['private_meetings', 'office_hours', 'attendance', 'recordings', 'public_recording_links'],
  },
  {
    title: 'Communication and support',
    description: 'Class chat, course community, updates, help requests, and follow-up plans.',
    keys: ['class_channels', 'self_paced_peer_space', 'announcements', 'help_requests', 'interventions', 'voice_dictation'],
  },
  {
    title: 'Learning experience and completion',
    description: 'Checkpoints, pacing plans, the student’s page layout, reminders, holidays, and certificates.',
    keys: ['knowledge_checks', 'learning_plans', 'student_experience_v2', 'learner_nudges', 'learning_skip_dates', 'certificates', 'grade_progress_csv', 'class_templates', 'calendar_subscriptions'],
  },
  {
    title: 'GitHub and automated checks',
    description: 'Repository syncing, GitHub App permissions, webhooks, Redo issues, and grade suggestions.',
    keys: [
      'github_sync',
      'github_app',
      'github_webhooks',
      'github_reconciliation',
      'github_issue_delivery_v2',
      'github_grade_suggestions',
    ],
  },
]

export const FEATURE_SWITCH_META: Record<string, FeatureSwitchInfo> = {
  class_templates: {
    label: 'Class templates',
    description: 'Save reusable class setup and create draft cohorts from it.',
  },
  attendance: {
    label: 'Attendance',
    description: 'Take attendance for live classes. Turning it on for the school enables it by default for program cohorts.',
  },
  voice_dictation: {
    label: 'Voice dictation',
    description: 'Lets users turn microphone recordings into editable drafts with OpenAI.',
  },
  grade_progress_csv: {
    label: 'Grade and progress CSV',
    description: 'Lets staff who can grade a cohort download learner grades and progress from its Learning tab.',
  },
  private_meetings: {
    label: 'Meetings',
    description: 'Lets learners book 1-on-1 meetings with staff during configured availability slots.',
  },
  office_hours: {
    label: 'Office hours',
    description: 'Shows scheduled live class and office-hour sessions on cohort calendars and Today.',
  },
  public_recording_links: {
    label: 'Recording links and web plays',
    description: 'Lets teaching staff share individual recordings without sign-in and see web play counts. Turning this off cancels all public links.',
  },
  recordings: {
    label: 'Recordings',
    description: 'Shows class video replays and watch progress in the cohort Recordings library.',
  },
  class_channels: {
    label: 'Class chat',
    description: 'Enables class chat and direct messages between learners and teaching staff.',
  },
  self_paced_peer_space: {
    label: 'Course community (self-paced)',
    description: 'Lets self-paced learners talk in class chat. Recommended when 5 or more learners are enrolled.',
  },
  knowledge_checks: {
    label: 'Checkpoints',
    description: 'Shows interactive quick-check questions with instant feedback inside lessons.',
  },
  help_requests: {
    label: 'Help requests',
    description: 'Lets learners ask lesson-specific questions that route to staff Support.',
  },
  github_sync: {
    label: 'GitHub sync and checks',
    description: 'Lets staff sync exercise submissions from student GitHub repositories and view check results.',
  },
  github_app: {
    label: 'GitHub App access',
    description: 'Verifies learner GitHub accounts and personal repositories through the installed GitHub App.',
  },
  github_webhooks: {
    label: 'GitHub webhooks',
    description: 'Receives live push and check-run updates from GitHub without waiting for a manual sync. Needs GitHub App access.',
  },
  github_reconciliation: {
    label: 'Hourly GitHub reconciliation',
    description: 'Runs an hourly background sync to catch missed commits or checks from verified repositories. Needs GitHub App access.',
  },
  github_issue_delivery_v2: {
    label: 'Reliable GitHub Redo issues',
    description: 'Posts and retries Redo feedback on the learner’s GitHub repository through a durable delivery queue. Needs GitHub App access.',
  },
  github_grade_suggestions: {
    label: 'GitHub grade suggestions',
    description: 'Suggests a grade in Grading based on each exercise’s configured check rules. Instructors always make the final grade decision.',
  },
  announcements: {
    label: 'Updates',
    description: 'Lets staff post school-wide or cohort-wide updates that appear in learners’ Updates feed.',
  },
  interventions: {
    label: 'Follow-up plans',
    description: 'Lets staff track follow-up plans and return plans for learners who fall behind or pause.',
  },
  learning_plans: {
    label: 'Learning plans',
    description: 'Enables milestone plans and learner-chosen weekly pace targets. Required when learner-chosen pace is on.',
  },
  student_experience_v2: {
    label: 'New student experience',
    description: 'Uses the streamlined Today, Learn outline, and My work layout for learners.',
  },
  learner_nudges: {
    label: 'Learner reminders',
    description: 'Sends gentle scheduled reminders when learners have upcoming targets or quiet streaks.',
  },
  certificates: {
    label: 'Certificates',
    description: 'Issues verifiable completion certificates after learners finish all required lessons and graded projects.',
  },
  learning_skip_dates: {
    label: 'Holidays and skip dates',
    description: 'Lets school admins preview and apply school holidays and cohort skip dates to unreleased lesson schedules.',
  },
  calendar_subscriptions: {
    label: 'Private calendars',
    description: 'Lets learners and staff subscribe to a private calendar link for their due dates and class sessions. Turning it off pauses existing links.',
  },
}

export function featureSwitchLabel(key: string): string {
  if (key === 'public_catalog_mode') return 'Public course catalog link'
  if (key === 'attendance_absence_threshold') return 'Attendance absence threshold'
  if (key === 'attendance_lates_per_absence') return 'Lates per absence'
  if (key === 'attendance_notify_observers') return 'Notify observers of attendance escalations'
  if (key === 'checkout_test_student_id') return 'Test student ID'
  if (key === 'offering_price_verified') return 'Price verified in Stripe'
  if (key === 'public_checkout_enabled') return 'Course checkout'
  if (key === 'review_offer') return 'Course review'
  if (key === 'review_response_time') return 'Typical review response time'
  return FEATURE_SWITCH_META[key]?.label || humanize(key)
}

export function resolveEffectiveSwitchState({
  key,
  cohortId,
  value,
  schoolDefault,
}: {
  key: string
  cohortId?: number
  value: boolean | null | undefined
  schoolDefault: boolean
}): { label: string; tone: BadgeTone; effectiveOn: boolean; extraBadge?: { label: string; tone: BadgeTone } } {
  const optIn = COHORT_OPT_IN_SWITCHES.has(key)

  if (!cohortId) {
    const on = value === true
    return {
      label: on ? 'On' : 'Off',
      tone: on ? 'success' : 'neutral',
      effectiveOn: on,
      extraBadge: optIn ? { label: 'Cohort opt-in', tone: 'info' } : undefined,
    }
  }

  if (optIn) {
    if (!schoolDefault) {
      return {
        label: 'Needs school switch',
        tone: value === true ? 'warning' : 'neutral',
        effectiveOn: false,
      }
    }
    if (value === true) {
      return { label: 'On', tone: 'success', effectiveOn: true }
    }
    if (value == null) {
      return {
        label: 'Off',
        tone: 'neutral',
        effectiveOn: false,
        extraBadge: { label: 'Cohort opt-in', tone: 'info' },
      }
    }
    return { label: 'Off', tone: 'neutral', effectiveOn: false }
  }

  const effectiveOn = key === 'voice_dictation'
    ? schoolDefault && value !== false
    : value == null ? schoolDefault : value === true
  return {
    label: effectiveOn ? 'On' : 'Off',
    tone: effectiveOn ? 'success' : 'neutral',
    effectiveOn,
  }
}

function SafeLink({ to, className, children }: { to: string; className?: string; children: React.ReactNode }) {
  const inRouter = useInRouterContext()
  if (inRouter) {
    return <Link to={to} className={className}>{children}</Link>
  }
  return <a href={to} className={className}>{children}</a>
}

export function FeatureSettings({
  cohortId,
  courseDelivery,
  onDraftChange,
  onAttendanceDraftChange,
  showReviewResponse = true,
  onEffectiveChange,
}: {
  cohortId?: number
  courseDelivery?: CohortSummary['course_delivery']
  onDraftChange?: (values: Record<string, boolean | null> | null) => void
  onAttendanceDraftChange?: (values: AttendanceSettings | null) => void
  showReviewResponse?: boolean
  onEffectiveChange?: (effective: Record<string, boolean>) => void
}) {
  const { schoolSlug, syncSession, user } = useAuthContext()
  const ownerEnableRestricted = user?.is_platform_owner !== true
  const [data, setData] = useState<FeatureSettingsData | null>(null)
  const [values, setValues] = useState<Record<string, boolean | null>>({})
  const [mode, setMode] = useState('automatic')
  const [attendanceDraft, setAttendanceDraft] = useState<AttendanceSettings>({})
  const [message, setMessage] = useState('')
  const [saving, setSaving] = useState(false)
  // Paused private calendar links waiting on the owner's restore-or-revoke choice.
  const [pausedLinksPrompt, setPausedLinksPrompt] = useState<number | null>(null)
  const attendanceInherited = courseDelivery === undefined
    ? Boolean(data?.attendance_inherited)
    : Boolean(data?.defaults.attendance) && courseDelivery === 'program'

  useEffect(() => {
    let active = true
    Promise.resolve().then(() => api.getFeatureSettings(cohortId)).then((result) => {
      if (!active) return
      if (!result.data) {
        setMessage('Could not load features. Reload to try again.')
        return
      }
      const { data } = result
      setData(data)
      setValues(
        Object.fromEntries(
          Object.entries(cohortId ? data.overrides : data.features).filter(
            ([key]) => key in FEATURE_SWITCH_META &&
              (!SCHOOL_ONLY_SWITCHES.has(key) || (!cohortId && Boolean(schoolSlug))) &&
              !(key === 'voice_dictation' && cohortId && !data.defaults.voice_dictation),
          ),
        ),
      )
      setMode(data.public_catalog_mode)
    }).catch(() => {
      if (active) setMessage('Could not load features. Reload to try again.')
    })
    return () => { active = false }
  }, [cohortId, schoolSlug])

  useEffect(() => {
    onAttendanceDraftChange?.(Object.keys(attendanceDraft).length ? attendanceDraft : null)
  }, [attendanceDraft, onAttendanceDraftChange])

  function setAttendance<K extends keyof AttendanceSettings>(key: K, value: AttendanceSettings[K]) {
    setAttendanceDraft((draft) => {
      const next = { ...draft }
      if (value === data?.[key]) delete next[key]
      else next[key] = value
      return next
    })
  }

  function setAttendanceNumber(key: 'attendance_absence_threshold' | 'attendance_lates_per_absence', input: HTMLInputElement) {
    if (input.validity.badInput || (input.value !== '' && !Number.isFinite(input.valueAsNumber))) {
      setMessage('Enter a whole number or leave the field blank.')
      return
    }
    setMessage('')
    setAttendance(key, input.value === '' ? null : input.valueAsNumber)
  }

  useEffect(() => {
    if (!data) return
    if (onDraftChange) {
      const saved = cohortId ? data.overrides : data.features
      onDraftChange(
        Object.entries(values).some(([key, value]) => (saved[key] ?? null) !== value) ? values : null,
      )
    }
    if (onEffectiveChange) {
      const next: Record<string, boolean> = {}
      for (const key of Object.keys(FEATURE_SWITCH_META)) {
        next[key] = resolveEffectiveSwitchState({
          key,
          cohortId,
          value: values[key],
          schoolDefault: key === 'attendance' && cohortId ? attendanceInherited : Boolean(data.defaults[key]),
        }).effectiveOn
      }
      onEffectiveChange(next)
    }
  }, [data, values, cohortId, attendanceInherited, onDraftChange, onEffectiveChange])

  async function save(pausedLinksChoice?: PausedCalendarLinksChoice) {
    const resumingCalendars = !cohortId && !ownerEnableRestricted &&
      values.calendar_subscriptions === true && data?.features.calendar_subscriptions !== true
    const pausedLinks = data?.paused_calendar_links ?? 0
    if (!pausedLinksChoice && resumingCalendars && pausedLinks > 0) {
      setPausedLinksPrompt(pausedLinks)
      return
    }
    setPausedLinksPrompt(null)
    setSaving(true)
    setMessage('')
    try {
      const features = { ...values }
      if (!cohortId && schoolSlug !== 'csg' && ownerEnableRestricted && features.voice_dictation === true) {
        delete features.voice_dictation
      }
      if (ownerEnableRestricted) {
        for (const key of OWNER_ENABLE_ONLY_SWITCHES) {
          if (key === 'public_recording_links' && data?.features[key] && features[key] === false) continue
          delete features[key]
        }
      }
      const result = await api.saveFeatureSettings(
        {
          features,
          ...attendanceDraft,
          ...(!cohortId ? { public_catalog_mode: mode } : {}),
          ...(pausedLinksChoice ? { paused_calendar_links: pausedLinksChoice } : {}),
        },
        cohortId,
      )
      if (result.data) {
        if (!cohortId && SESSION_SWITCHES.some((key) => result.data!.features[key] !== data?.features[key])) void syncSession()
        setData(result.data)
        setAttendanceDraft({})
        setMessage(
          pausedLinksChoice === 'revoke'
            ? 'Features saved. Paused calendar links were revoked; people can subscribe again.'
            : 'Features saved. Changes appear when learners refresh.',
        )
      } else if (result.errorCode === 'paused_calendar_links_choice_required') {
        // Links were paused after this page loaded: refresh the count and ask.
        const fresh = await api.getFeatureSettings(cohortId)
        if (fresh.data) setData(fresh.data)
        setPausedLinksPrompt(fresh.data?.paused_calendar_links ?? null)
        if (!fresh.data?.paused_calendar_links) setMessage(result.error || 'Could not save features. Try again.')
      } else {
        setMessage(result.error || 'Could not save features. Your choices are preserved; try again.')
      }
    } catch {
      setMessage('Could not save features. Your choices are preserved; try again.')
    } finally {
      setSaving(false)
    }
  }

  const changesHref = cohortId ? `/admin/settings?tab=changes&cohort_id=${cohortId}` : '/admin/settings?tab=changes'

  return (
    <section className="app-surface space-y-5 p-5" aria-label={cohortId ? 'Cohort features' : 'School features'}>
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0 space-y-1">
          <h2 className="text-lg font-bold text-ink">Features</h2>
          <p className="text-sm text-ink-secondary">
            {cohortId
              ? 'Inherit school defaults or choose a different setting for this cohort.'
              : 'School defaults apply unless a cohort overrides them.'}{' '}
            Turning a feature off preserves its saved data.
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-3">
          {cohortId && (
            <SafeLink
              to="/admin/settings"
              className="app-link inline-flex min-h-11 items-center gap-1.5 text-sm font-semibold"
            >
              <Settings2 className="h-4 w-4 shrink-0" aria-hidden="true" />
              School defaults
            </SafeLink>
          )}
          <SafeLink
            to={changesHref}
            className="app-link inline-flex min-h-11 items-center gap-1.5 text-sm font-semibold"
          >
            <History className="h-4 w-4 shrink-0" aria-hidden="true" />
            View changes
          </SafeLink>
        </div>
      </div>

      <p className="rounded-xl border border-line bg-surface-sunken px-4 py-3 text-xs leading-5 text-ink-secondary">
        Switches marked <strong>Cohort opt-in</strong> stay Off by default on each cohort until both the school switch
        and that cohort are turned On.
      </p>

      {data && (
        <>
          <div className="space-y-6">
            {FEATURE_SWITCH_GROUPS.map((group) => (
              <div key={group.title} className="space-y-3">
                <div className="border-b border-line pb-2">
                  <h3 className="text-sm font-bold text-ink">{group.title}</h3>
                  <p className="text-xs text-ink-muted">{group.description}</p>
                </div>
                <div className="grid gap-4 sm:grid-cols-2">
                  {group.keys.map((key) => {
                    if (SCHOOL_ONLY_SWITCHES.has(key) && (cohortId || !schoolSlug)) return null
                    if (key === 'voice_dictation' && (!schoolSlug || (cohortId && !data.defaults.voice_dictation))) return null
                    const canDisableLinks = key === 'public_recording_links' && data.features[key] && ownerEnableRestricted
                    const unavailable = ownerEnableRestricted && OWNER_ENABLE_ONLY_SWITCHES.has(key) && !canDisableLinks
                    const voiceOwnerOnly = key === 'voice_dictation' && !cohortId && schoolSlug !== 'csg' && ownerEnableRestricted
                    const meta = FEATURE_SWITCH_META[key]
                    const descriptionId = `feature-help-${key}`
                    const schoolOn = key === 'attendance' && cohortId
                      ? attendanceInherited
                      : Boolean(data.defaults[key])
                    const state = resolveEffectiveSwitchState({
                      key,
                      cohortId,
                      value: values[key],
                      schoolDefault: schoolOn,
                    })
                    return (
                      <div key={key} className="flex flex-col gap-3 rounded-xl border border-line bg-surface-sunken/50 p-3.5 text-sm font-semibold text-ink">
                      <label className="flex flex-col gap-2">
                        <span className="flex flex-wrap items-center justify-between gap-2">
                          <span>{meta.label}</span>
                          <span className="flex flex-wrap items-center gap-1.5">
                            <Badge tone={state.tone}>{state.label}</Badge>
                            {state.extraBadge && (
                              <Badge tone={state.extraBadge.tone}>{state.extraBadge.label}</Badge>
                            )}
                          </span>
                        </span>
                        <select
                          disabled={saving || unavailable}
                          aria-describedby={descriptionId}
                          className="app-control min-w-0 font-normal"
                          value={values[key] == null ? 'inherit' : values[key] ? 'on' : 'off'}
                          onChange={(e) =>
                            setValues((v) => ({
                              ...v,
                              [key]: e.target.value === 'inherit' ? null : e.target.value === 'on',
                            }))
                          }
                        >
                          {cohortId && (
                            <option value="inherit">
                              Inherit → {COHORT_OPT_IN_SWITCHES.has(key) ? 'Off' : schoolOn ? 'On' : 'Off'}
                            </option>
                          )}
                          <option value="on" disabled={voiceOwnerOnly || canDisableLinks}>On</option>
                          <option value="off">Off</option>
                        </select>
                        <span id={descriptionId} className="text-xs font-normal leading-5 text-ink-secondary">
                          {unavailable ? 'Not available for schools yet' : meta.description}
                          {(voiceOwnerOnly || canDisableLinks) && ' Only the platform owner can turn this on.'}
                          {cohortId && COHORT_OPT_IN_SWITCHES.has(key) && !schoolOn && (
                            <> Turn on at the school level first so this cohort can use it.</>
                          )}
                        </span>
                      </label>
                      {key === 'attendance' && data.attendance_absence_threshold_default !== undefined && (
                        <div className="grid gap-3 border-t border-line pt-3">
                          <label className="space-y-1">
                            <span>Missed classes before follow-up</span>
                            <input type="number" min={1} max={20} step={1} disabled={saving}
                              placeholder={`Default: ${data.attendance_absence_threshold_default}`}
                              className="app-control min-h-11 w-full text-base font-normal"
                              value={('attendance_absence_threshold' in attendanceDraft ? attendanceDraft.attendance_absence_threshold : data.attendance_absence_threshold) ?? ''}
                              onChange={(event) => setAttendanceNumber('attendance_absence_threshold', event.target)} />
                          </label>
                          {cohortId ? <label className="space-y-1">
                            <span>Lates per absence</span>
                            <input type="number" min={1} step={1} disabled={saving} placeholder="Off"
                              className="app-control min-h-11 w-full text-base font-normal"
                              value={('attendance_lates_per_absence' in attendanceDraft ? attendanceDraft.attendance_lates_per_absence : data.attendance_lates_per_absence) ?? ''}
                              onChange={(event) => setAttendanceNumber('attendance_lates_per_absence', event.target)} />
                            <span className="block text-xs font-normal text-ink-secondary">Leave blank to keep late arrivals out of the absence count.</span>
                          </label> : <label className="flex min-h-11 items-center gap-3">
                            <input type="checkbox" className="size-5 shrink-0" disabled={saving}
                              checked={attendanceDraft.attendance_notify_observers ?? data.attendance_notify_observers ?? false}
                              onChange={(event) => setAttendance('attendance_notify_observers', event.target.checked)} />
                            <span>Notify observers of attendance escalations</span>
                          </label>}
                        </div>
                      )}
                      </div>
                    )
                  })}
                </div>
              </div>
            ))}
          </div>

          {!cohortId && (
            <label className="flex flex-col gap-1.5 rounded-xl border border-line bg-surface-sunken/50 p-3.5 text-sm font-semibold text-ink">
              Public course catalog link
              <select
                disabled={saving}
                className="app-control min-w-0 font-normal"
                value={mode}
                onChange={(e) => setMode(e.target.value)}
              >
                <option value="automatic">Automatic (show when at least one paid course is public)</option>
                <option value="always">Always show</option>
                <option value="hidden">Hidden</option>
              </select>
              <span className="text-xs font-normal text-ink-secondary">
                Controls whether the public Courses catalog link appears on the sign-in and home pages.
              </span>
            </label>
          )}

          {!onDraftChange && (
            <Button disabled={saving} onClick={() => void save()}>
              {saving ? 'Saving…' : 'Save features'}
            </Button>
          )}
        </>
      )}

      <Modal
        open={pausedLinksPrompt !== null}
        onClose={() => setPausedLinksPrompt(null)}
        title="Turn private calendars back on?"
        subtitle={pausedLinksPrompt === 1
          ? '1 private calendar link was paused.'
          : `${pausedLinksPrompt ?? 0} private calendar links were paused.`}
        icon={<span className="flex h-10 w-10 items-center justify-center rounded-xl bg-surface-sunken text-ink-secondary"><CalendarDays className="h-5 w-5" aria-hidden="true" /></span>}
        size="md"
        footer={
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Button variant="secondary" onClick={() => setPausedLinksPrompt(null)}>Cancel</Button>
          </div>
        }
      >
        <div className="space-y-4">
          <p className="text-sm leading-6 text-ink-secondary">
            People who subscribed before calendars were turned off still have these links. Choose what happens to them when calendars come back on.
          </p>
          <div className="space-y-1.5">
            <Button fullWidth disabled={saving} onClick={() => void save('restore')}>
              Turn back on and restore them
            </Button>
            <p className="text-xs leading-5 text-ink-secondary">Existing links start updating again.</p>
          </div>
          <div className="space-y-1.5">
            <Button fullWidth variant="danger" disabled={saving} onClick={() => void save('revoke')}>
              Turn back on and revoke them all
            </Button>
            <p className="text-xs leading-5 text-ink-secondary">Every paused link stops working for good. People re-subscribe to get a new link.</p>
          </div>
        </div>
      </Modal>

      {showReviewResponse && <ReviewResponseSettings key={cohortId || 'school'} cohortId={cohortId} />}
      {message && <p role="status" className="text-sm text-ink-secondary">{message}</p>}
    </section>
  )
}
