import { useEffect, useId, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { Button } from '../../../components/ui/Button'
import { Modal } from '../../../components/shared/Modal'
import { RecordLink } from '../../../components/shared/RecordLink'
import { api } from '../../../lib/api'
import { humanize } from '../../../lib/glossary'
import { useGuardedLinkClick, useLeaveGuard } from '../../../lib/useLeaveGuard'
import type { CurriculumSummary } from '../../../types/api'
import type { components } from '../../../types/api.generated'
import { DeliveryChoice } from '../cohortSettings/DeliveryChoice'
import {
  ClassTemplateEmailSection,
  sanitizeEmailPhaseModules,
  type EmailDefaults,
  type EmailOptions,
} from './ClassTemplateEmailSection'

type Template = components['schemas']['ClassTemplate']
type Defaults = components['schemas']['ClassTemplateDefaults']
type Binding = components['schemas']['ClassTemplateDateBinding'] | null
type Module = NonNullable<components['schemas']['CurriculumDetail']['modules']>[number]

const EMPTY_DEFAULTS: Defaults = {
  course_delivery: 'program', require_end_date: false, end: null, date_inputs: [],
  modules: [], phases: [], roles: [], chat: [], sessions: [], meetings: null,
  attendance: {}, reminders: {},
}

const inputClass = 'app-control mt-1 min-h-11 w-full'
const labelClass = 'block min-w-0 break-words text-sm font-semibold text-ink-secondary'
const releasePatternLabels = {
  weekdays: 'Weekdays', mon_thu: 'Mon–Thu', weekdays_sat: 'Mon–Sat',
  mwf: 'Mon/Wed/Fri', tth: 'Tue/Thu', daily: 'Daily',
}

export function ClassTemplateEditor({ template, curricula, email, onClose, onSaved }: {
  template: Template | null
  curricula: CurriculumSummary[]
  /** Present only while cohort email is on; otherwise saved email defaults pass through unchanged. */
  email?: EmailOptions
  onClose: () => void
  onSaved: () => void
}) {
  const curriculumInputId = useId()
  const moduleInputPrefix = useId()
  const [name, setName] = useState(template?.name || '')
  const [curriculum, setCurriculum] = useState(template?.curriculum_id || 0)
  const [defaults, setDefaults] = useState(template?.defaults ?? EMPTY_DEFAULTS)
  const [catalog, setCatalog] = useState<{ curriculum: number; modules: Module[]; error: string } | null>(null)
  const [moduleAttempt, setModuleAttempt] = useState(0)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  const [askingLeave, setAskingLeave] = useState(false)
  const leaveAnswer = useRef<((leave: boolean) => void) | null>(null)
  const savedCurriculumModules = useRef(new Map<number, {
    modules: Defaults['modules']
    phaseModuleIds: Map<string, number[]>
    emailPhaseBindings?: EmailDefaults['phase_bindings']
  }>())
  const initialSnapshot = useRef(JSON.stringify({
    name: template?.name || '',
    curriculum: template?.curriculum_id || 0,
    defaults: template?.defaults ?? EMPTY_DEFAULTS,
  }))
  const dirty = !saving && JSON.stringify({ name, curriculum, defaults }) !== initialSnapshot.current
  const finishLeave = (leave: boolean) => {
    leaveAnswer.current?.(leave)
    leaveAnswer.current = null
    setAskingLeave(false)
  }
  const { confirmLeave, release } = useLeaveGuard({
    dirty,
    confirm: () => new Promise<boolean>((resolve) => {
      leaveAnswer.current?.(false)
      leaveAnswer.current = resolve
      setAskingLeave(true)
    }),
  })
  const guardLeave = useGuardedLinkClick(() => confirmLeave())
  useEffect(() => {
    if (!dirty && leaveAnswer.current) finishLeave(false)
  }, [dirty])
  useEffect(() => () => leaveAnswer.current?.(false), [])
  const loaded = catalog?.curriculum === curriculum
  const modules = loaded ? catalog.modules : []
  const activeModules = modules.map(mod => defaults.modules.find(row => row.module_id === mod.id) ?? {
    module_id: mod.id, name: mod.name, assigned: template?.curriculum_id !== curriculum,
    release_pattern: mod.schedule_days || '', day_offset: 0, start: null,
  })
  const update = <Key extends keyof Defaults>(key: Key, value: Defaults[Key]) => setDefaults(current => ({ ...current, [key]: value }))
  function updatePhases(phases: Defaults['phases']) {
    const keys = new Set(phases.map(phase => phase.key))
    for (const [id, cached] of savedCurriculumModules.current) {
      const phaseModuleIds = new Map([...cached.phaseModuleIds].filter(([key]) => keys.has(key)))
      if (phaseModuleIds.size !== cached.phaseModuleIds.size) {
        savedCurriculumModules.current.set(id, { ...cached, phaseModuleIds })
      }
    }
    update('phases', phases)
  }

  const duplicateChatLabels = (() => {
    const counts = new Map<string, { label: string; count: number }>()
    for (const row of defaults.chat) {
      const label = row.label.trim()
      if (!label) continue
      const key = label.toLowerCase()
      const current = counts.get(key)
      counts.set(key, { label: current?.label ?? label, count: (current?.count ?? 0) + 1 })
    }
    return [...counts.values()].filter(entry => entry.count > 1).map(entry => entry.label)
  })()
  const anchors = [
    { key: 'start_date', label: 'Cohort start' }, { key: 'end_date', label: 'Cohort end' },
    ...defaults.date_inputs.filter(row => row.key).map(row => ({ key: `date:${row.key}`, label: row.label || row.key })),
    ...defaults.phases.filter(row => row.key).flatMap(row => [
      { key: `phase:${row.key}:start`, label: `${row.label || row.key} start` },
      { key: `phase:${row.key}:end`, label: `${row.label || row.key} end` },
    ]),
    ...activeModules.filter(row => row.assigned).flatMap(row => [
      { key: `module:${row.module_id}:start`, label: `${row.name} module start` },
      { key: `module:${row.module_id}:end`, label: `${row.name} module end` },
    ]),
  ]

  useEffect(() => {
    if (!curriculum) return
    const controller = new AbortController()
    void api.getCurriculum(curriculum, controller.signal).then(result => {
      if (controller.signal.aborted) return
      setCatalog({
        curriculum, modules: result.data?.curriculum.modules ?? [],
        error: result.data ? '' : result.error || 'Could not load curriculum modules.',
      })
    })
    return () => controller.abort()
  }, [curriculum, moduleAttempt])

  async function save(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (saving || !loaded || catalog.error) return

    setSaving(true)
    setError('')
    try {
      const result = await api.saveClassTemplate({ name: name.trim(), curriculum_id: curriculum, defaults: { ...defaults, modules: activeModules } }, template?.id)
      if (result.data) {
        release()
        onSaved()
      } else {
        setError(result.error || 'Could not save the template.')
      }
    } finally {
      setSaving(false)
    }
  }

  return (
    <Modal open title={template ? 'Edit class template' : 'New class template'} size="xl" onClose={() => { if (!saving) onClose() }}>
      <form className="space-y-5" onSubmit={save} onInvalidCapture={event => {
        const section = (event.target as HTMLElement).closest('details')
        if (section) section.open = true
      }}>
        {template && <p className="text-sm text-ink-secondary">Saving creates version {template.version + 1} for future cohorts.</p>}
        <fieldset className="space-y-5" disabled={saving}>
          <div className="grid gap-3 sm:grid-cols-2">
            <label className={labelClass}>Template name<input value={name} maxLength={120} required onChange={event => setName(event.target.value)} className={inputClass} /></label>
            <div>
              <label htmlFor={curriculumInputId} className={labelClass}>Curriculum</label>
              <select id={curriculumInputId} required value={curriculum || ''} className={inputClass} onChange={event => {
                const nextCurriculum = Number(event.target.value)
                if (nextCurriculum === curriculum) return
                if (curriculum > 0) {
                  const phaseModuleIds = new Map<string, number[]>()
                  for (const row of defaults.phases) {
                    if (row.key) phaseModuleIds.set(row.key, [...row.module_ids])
                  }
                  savedCurriculumModules.current.set(curriculum, {
                    modules: (loaded && !catalog.error ? activeModules : defaults.modules).map(row => ({
                      ...row,
                      start: row.start ? { ...row.start } : null,
                    })),
                    phaseModuleIds,
                    emailPhaseBindings: defaults.cohort_email?.phase_bindings,
                  })
                }
                const restored = nextCurriculum > 0 ? savedCurriculumModules.current.get(nextCurriculum) : undefined
                setCurriculum(nextCurriculum)
                setDefaults(current => ({
                  ...current,
                  modules: restored ? restored.modules.map(row => ({ ...row, start: row.start ? { ...row.start } : null })) : [],
                  phases: current.phases.map(row => ({
                    ...row,
                    module_ids: row.key && restored?.phaseModuleIds.has(row.key)
                      ? [...restored.phaseModuleIds.get(row.key)!]
                      : [],
                  })),
                  ...(current.cohort_email
                    ? {
                        cohort_email: {
                          ...current.cohort_email,
                          phase_bindings: sanitizeEmailPhaseModules(
                            current.cohort_email.phase_bindings,
                            restored?.emailPhaseBindings,
                          ),
                        },
                      }
                    : {}),
                }))
              }}>
                <option value="">Choose a curriculum</option>
                {curricula.filter(row => row.status !== 'archived').map(row => <option value={row.id} key={row.id}>{row.name}</option>)}
              </select>
            </div>
          </div>
          <DeliveryChoice value={defaults.course_delivery} onChange={value => update('course_delivery', value)} />

          <Section title="Dates and curriculum" detail="Offsets count calendar days. Module starts align to the curriculum’s first release weekday.">
            <Check checked={defaults.require_end_date} setChecked={value => update('require_end_date', value)}>Require an end date</Check>
            <DateBinding label="Cohort end" empty="Enter when creating a cohort" anchors={anchors.filter(anchor => anchor.key !== 'end_date')} value={defaults.end} setValue={value => update('end', value)} />
            <Rows title="School-calendar date" rows={defaults.date_inputs} add={() => ({ key: '', label: '', required: true })} update={value => update('date_inputs', value)}>
              {(row, set) => <><KeyLabel row={row} set={set} /><Check checked={row.required} setChecked={value => set({ ...row, required: value })}>Mark missing dates for setup</Check></>}
            </Rows>
            {curriculum > 0 && !loaded && <p role="status" className="text-sm">Loading curriculum modules…</p>}
            {loaded && catalog.error && <div className="space-y-2">
              <p className="text-sm text-danger-ink" role="alert">{catalog.error}</p>
              <Button variant="secondary" onClick={() => { setCatalog(null); setModuleAttempt(value => value + 1) }}>Retry modules</Button>
            </div>}
            {activeModules.map((row, index) => {
              const set = (next: typeof row) => update('modules', activeModules.map((item, i) => i === index ? next : item))
              const checkboxId = `${moduleInputPrefix}-${row.module_id}`
              return <div key={row.module_id} className="space-y-2 rounded-xl border border-line p-3">
                <div className="flex flex-wrap items-center gap-x-2 gap-y-1 text-sm font-medium text-ink-secondary">
                  <label htmlFor={checkboxId} className="inline-flex min-h-11 min-w-11 cursor-pointer items-center justify-center sm:min-w-0">
                    <input
                      id={checkboxId}
                      type="checkbox"
                      aria-label={`Include ${row.name}`}
                      className="size-4 shrink-0"
                      checked={row.assigned}
                      onChange={event => set({ ...row, assigned: event.target.checked })}
                    />
                  </label>
                  <RecordLink
                    record={{ type: 'module', id: row.module_id }}
                    variant="plain"
                    touchTarget
                    onClick={guardLeave}
                    className="min-w-0 break-words font-semibold text-ink"
                  >
                    {row.name}
                  </RecordLink>
                  <span>{' · '}{humanize(row.release_pattern, releasePatternLabels)}</span>
                </div>
                {row.assigned && <DateBinding label="Module start" empty="Curriculum offset" anchors={anchors.filter(anchor => !anchor.key.startsWith(`module:${row.module_id}:`))} value={row.start} setValue={value => set({ ...row, start: value })} />}
              </div>
            })}
            <Rows title="Phase" rows={defaults.phases} add={() => ({ key: '', label: '', start: null, end: null, module_ids: [] })} update={updatePhases}>
              {(row, set) => <>
                <KeyLabel row={row} set={set} />
                <div className="grid gap-3 sm:grid-cols-2">
                  <DateBinding label="Phase start" empty="Choose later" anchors={anchors.filter(anchor => !anchor.key.startsWith(`phase:${row.key}:`))} value={row.start} setValue={value => set({ ...row, start: value })} />
                  <DateBinding label="Phase end" empty="Optional" anchors={anchors.filter(anchor => anchor.key !== `phase:${row.key}:end`)} value={row.end} setValue={value => set({ ...row, end: value })} />
                </div>
                {activeModules.some(mod => mod.assigned) && <fieldset>
                  <legend className={labelClass}>Phase modules</legend>
                  {activeModules.filter(mod => mod.assigned).map(mod => <Check key={mod.module_id} checked={row.module_ids.includes(mod.module_id)} setChecked={value => set({
                    ...row, module_ids: value ? [...row.module_ids, mod.module_id] : row.module_ids.filter(id => id !== mod.module_id),
                  })}>{mod.name}</Check>)}
                </fieldset>}
              </>}
            </Rows>
          </Section>

          <Section title="Staff and class chat">
            <Rows<Defaults['roles'][number]> title="Staff role" rows={defaults.roles} add={() => ({ key: '', label: '', required: true })} update={value => update('roles', value)}>
              {(row, set) => <>
                <KeyLabel row={row} set={set} />
                <label className={labelClass}>Display title (optional)
                  <input className={inputClass} maxLength={120} value={row.title || ''} onChange={event => set({ ...row, title: event.target.value || undefined })} />
                </label>
                <Check checked={row.required} setChecked={value => set({ ...row, required: value })}>Mark unassigned roles for setup</Check>
              </>}
            </Rows>
            <Rows title="Chat definition" rows={defaults.chat} add={() => ({ key: '', label: '', visibility: 'cohort' as const })} update={value => update('chat', value)}>
              {(row, set) => <><KeyLabel row={row} set={set} />
                <label className={labelClass}>Visibility<select className={inputClass} value={row.visibility} onChange={event => set({ ...row, visibility: event.target.value === 'staff' ? 'staff' : 'cohort' })}>
                  <option value="cohort">Learners and staff</option><option value="staff">Staff only</option>
                </select></label></>}
            </Rows>
            {duplicateChatLabels.length > 0 && (
              <p role="status" className="rounded-xl border border-warning-line bg-warning-soft p-3 text-sm text-warning-ink">
                Duplicate conversation {duplicateChatLabels.length === 1 ? 'name' : 'names'}: {duplicateChatLabels.join(', ')}. Conflicting defaults are flagged for review during cohort setup.
              </p>
            )}
          </Section>

          <Section title="Sessions and Meetings" detail="Session times use the school time zone. Draft sessions require current joining details before learners can see them.">
            <Rows title="Draft session" rows={defaults.sessions} add={() => ({
              event_kind: 'live_class' as const, title: '', description: null, date: { anchor: 'start_date', offset_days: 0 },
              local_time: '', duration_minutes: 60, recurrence: 'once' as const,
            })} update={value => update('sessions', value)}>
              {(row, set) => <>
                <label className={labelClass}>Session title<input className={inputClass} required maxLength={120} value={row.title} onChange={event => set({ ...row, title: event.target.value })} /></label>
                <label className={labelClass}>Description<textarea className={inputClass} maxLength={2000} value={row.description || ''} onChange={event => set({ ...row, description: event.target.value || null })} /></label>
                <div className="grid gap-3 sm:grid-cols-2">
                  <label className={labelClass}>Session type<select className={inputClass} value={row.event_kind} onChange={event => set({ ...row, event_kind: event.target.value === 'office_hours' ? 'office_hours' : 'live_class' })}>
                    <option value="live_class">Live class</option><option value="office_hours">Office hours</option>
                  </select></label>
                  <label className={labelClass}>Recurrence<select className={inputClass} value={row.recurrence} onChange={event => set({ ...row, recurrence: event.target.value === 'weekly' ? 'weekly' : 'once' })}>
                    <option value="once">One time</option><option value="weekly">Weekly</option>
                  </select></label>
                  <label className={labelClass}>Local time<input className={inputClass} type="time" required value={row.local_time} onChange={event => set({ ...row, local_time: event.target.value })} /></label>
                  <NumberField label="Duration in minutes" value={row.duration_minutes} min={1} max={1440} required setValue={value => set({ ...row, duration_minutes: value ?? 0 })} />
                </div>
                <DateBinding label="Session date" empty="Choose later" anchors={anchors} value={row.date} setValue={value => set({ ...row, date: value })} />
              </>}
            </Rows>
            <Check checked={defaults.meetings !== null} setChecked={value => update('meetings', value ? { duration_minutes: 60, weeks: 3, max_student_changes: 1, reschedule_cutoff_hours: 24 } : null)}>Include Meetings defaults</Check>
            {defaults.meetings && <div className="grid gap-3 sm:grid-cols-2">
              <NumberField label="Meeting length in minutes" min={1} max={1440} value={defaults.meetings.duration_minutes} setValue={value => update('meetings', { ...defaults.meetings, duration_minutes: value })} />
              <NumberField label="Weeks" min={1} max={104} value={defaults.meetings.weeks} setValue={value => update('meetings', { ...defaults.meetings, weeks: value })} />
              <NumberField label="Learner reschedules" min={0} max={100} value={defaults.meetings.max_student_changes} setValue={value => update('meetings', { ...defaults.meetings, max_student_changes: value })} />
              <NumberField label="Reschedule cutoff in hours" min={0} max={8760} value={defaults.meetings.reschedule_cutoff_hours} setValue={value => update('meetings', { ...defaults.meetings, reschedule_cutoff_hours: value })} />
            </div>}
          </Section>

          {email && <Section title="Cohort email" detail={loaded ? undefined : 'Choose a curriculum to bind email phases to its modules.'}>
            <ClassTemplateEmailSection
              value={defaults.cohort_email}
              options={email}
              delivery={defaults.course_delivery}
              modules={activeModules.filter(row => row.assigned).map(row => ({ id: row.module_id, name: row.name }))}
              modulesReady={loaded && !catalog.error}
              onRemovePhase={key => {
                for (const [id, cached] of savedCurriculumModules.current) {
                  if (cached.emailPhaseBindings && Object.hasOwn(cached.emailPhaseBindings, key)) {
                    savedCurriculumModules.current.set(id, {
                      ...cached,
                      emailPhaseBindings: Object.fromEntries(
                        Object.entries(cached.emailPhaseBindings).filter(([cachedKey]) => cachedKey !== key),
                      ),
                    })
                  }
                }
              }}
              onChange={value => update('cohort_email', value)}
            />
          </Section>}

          <Section title="Attendance and reminders">
            <div className="grid gap-3 sm:grid-cols-2">
              <NumberField label="Absence threshold" min={1} max={20} value={defaults.attendance.attendance_absence_threshold} setValue={value => update('attendance', { ...defaults.attendance, attendance_absence_threshold: value })} />
              <NumberField label="Lates per absence" min={1} value={defaults.attendance.attendance_lates_per_absence} setValue={value => update('attendance', { ...defaults.attendance, attendance_lates_per_absence: value })} />
            </div>
            <Check checked={defaults.reminders.learner_nudges === true} setChecked={value => update('reminders', { learner_nudges: value })}>Enable learner reminders where the school switch is on</Check>
          </Section>
        </fieldset>
        {error && <p role="alert" className="rounded-xl bg-danger-soft p-3 text-sm text-danger-ink">{error}</p>}
        <div className="flex flex-wrap gap-2">
          <Button type="submit" disabled={saving || !loaded || !!catalog.error}>{saving ? 'Saving…' : template ? 'Save new version' : 'Save template'}</Button>
          <Button variant="secondary" disabled={saving} onClick={onClose}>Cancel</Button>
        </div>
      </form>
      {askingLeave && createPortal(
        <Modal
          open
          onClose={() => finishLeave(false)}
          title="Leave without saving?"
          subtitle="Your unsaved changes will be discarded."
          footer={
            <div className="flex flex-wrap gap-2">
              <Button variant="secondary" onClick={() => finishLeave(false)}>Keep editing</Button>
              <Button variant="danger" onClick={() => finishLeave(true)}>Discard changes and leave</Button>
            </div>
          }
        />,
        document.body,
      )}
    </Modal>
  )
}

function Section({ title, detail, children }: { title: string; detail?: string; children: React.ReactNode }) {
  return <details className="rounded-xl border border-line">
    <summary className="min-h-11 cursor-pointer px-4 py-3 font-bold text-ink">{title}</summary>
    <div className="space-y-4 border-t border-line p-4">
      {detail && <p className="text-sm text-ink-secondary">{detail}</p>}
      {children}
    </div>
  </details>
}

function Rows<Row>({ title, rows, add, update, children }: {
  title: string
  rows: Row[]
  add: () => Row
  update: (next: Row[]) => void
  children: (row: Row, set: (next: Row) => void) => React.ReactNode
}) {
  return <div className="space-y-3">
    {rows.map((row, index) => <fieldset key={index} className="min-w-0 space-y-3 rounded-xl border border-line p-3">
      <legend className="px-1 text-sm font-bold">{title}</legend>
      {children(row, next => update(rows.map((value, i) => i === index ? next : value)))}
      <Button variant="secondary" onClick={() => update(rows.filter((_, i) => i !== index))}>Remove {title.toLowerCase()}</Button>
    </fieldset>)}
    <Button variant="secondary" onClick={() => update([...rows, add()])}>Add {title.toLowerCase()}</Button>
  </div>
}

function KeyLabel<Row extends { key: string; label: string }>({ row, set }: { row: Row; set: (row: Row) => void }) {
  return <div className="grid gap-3 sm:grid-cols-2">
    <label className={labelClass}>Label<input className={inputClass} required maxLength={120} value={row.label}
      onChange={event => set({ ...row, label: event.target.value })}
      onBlur={() => {
        if (!row.key) {
          const key = row.label.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^[^a-z]+|-$/g, '').slice(0, 40)
          set({ ...row, key })
        }
      }} /></label>
    <label className={labelClass}>Setup key<input className={inputClass} required pattern={String.raw`[a-z][a-z0-9_\-]{0,39}`} maxLength={40} value={row.key} onChange={event => set({ ...row, key: event.target.value })} /></label>
  </div>
}

function Check({ checked, setChecked, children }: { checked: boolean; setChecked: (value: boolean) => void; children: React.ReactNode }) {
  return <label className="flex min-h-11 cursor-pointer items-center gap-2 break-words text-sm font-medium text-ink-secondary">
    <input type="checkbox" className="size-4 shrink-0" checked={checked} onChange={event => setChecked(event.target.checked)} /><span className="min-w-0">{children}</span>
  </label>
}

function NumberField({ label, value, min, max, required, setValue }: {
  label: string; value?: number; min: number; max?: number; required?: boolean; setValue: (value?: number) => void
}) {
  const [editingEmpty, setEditingEmpty] = useState(false)

  return <label className={labelClass}>{label}
    <input className={inputClass} type="number" min={min} max={max} step={1} required={required} value={editingEmpty ? '' : value ?? ''}
      onBlur={() => setEditingEmpty(false)} onChange={event => {
        const number = event.target.valueAsNumber
        const empty = Number.isNaN(number)
        setEditingEmpty(empty)
        setValue(empty ? undefined : number)
      }} />
  </label>
}

function DateBinding({ label, empty, value, anchors, setValue }: {
  label: string; empty: string; value: Binding; anchors: { key: string; label: string }[]; setValue: (value: Binding) => void
}) {
  return <div className="grid gap-3 sm:grid-cols-[minmax(0,2fr)_minmax(0,1fr)]">
    <label className={labelClass}>{label}<select className={inputClass} value={value?.anchor ?? ''} onChange={event => setValue(event.target.value ? { anchor: event.target.value, offset_days: value?.offset_days ?? 0 } : null)}>
      <option value="">{empty}</option>
      {value && !anchors.some(anchor => anchor.key === value.anchor) && <option value={value.anchor}>Unavailable anchor</option>}
      {anchors.map(anchor => <option key={anchor.key} value={anchor.key}>{anchor.label}</option>)}
    </select></label>
    {value && <NumberField label="Day offset" min={-3650} max={3650} value={value.offset_days} required setValue={offset => setValue({ ...value, offset_days: offset ?? 0 })} />}
  </div>
}
