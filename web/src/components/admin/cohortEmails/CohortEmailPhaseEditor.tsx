import { useState } from 'react'
import { Plus } from 'lucide-react'
import { Button } from '../../ui/Button'
import { configControl, configLabel, configSection, type EmailConfiguration } from './configurationFields'

type Phase = EmailConfiguration['phase_bindings'][string]
type Anchor = NonNullable<Phase['start_anchor']>
type RelativeTo = NonNullable<Anchor['relative_to']>

const cohortDates = { cohort_start: 'Cohort start', cohort_end: 'Cohort end' }
const offsetDates = { ...cohortDates, phase_start: 'Phase start', phase_end: 'Phase end' }
const anchorLabels = {
  ...cohortDates, date: 'School calendar date', offset: 'Days from a cohort or phase date',
  module_start: 'First teaching day of a module', module_end: 'Last teaching day of a module',
}

const aliases = {
  instructor_name: 'Instructor name', program_lead_name: 'Program lead name',
  program_lead_title: 'Program lead title', lead_instructor_name: 'Lead instructor name',
  live_start_date: 'Live class start date', live_class_link: 'Live class link',
}

function AnchorEditor({
  label, value, draft, onChange,
}: {
  label: string
  value: Anchor | null | undefined
  draft: EmailConfiguration
  onChange: (anchor: Anchor | null) => void
}) {
  return (
    <div className="min-w-0 space-y-2">
      <label className={configLabel}>
        <span>{label}</span>
        <select className={configControl} value={value?.kind ?? ''} onChange={(event) => {
          const kind = event.target.value as Anchor['kind'] | ''
          switch (kind) {
            case 'offset':
              return onChange({ kind, relative_to: 'cohort_start', days: 0 })
            case 'date':
              return onChange({ kind, date: null })
            case 'module_start':
            case 'module_end':
              return onChange({ kind, module_id: null })
            default:
              return onChange(kind ? { kind } : null)
          }
        }}>
          <option value="">No date selected</option>
          {Object.entries(anchorLabels).map(([kind, name]) => <option value={kind} key={kind}>{name}</option>)}
        </select>
      </label>
      {value?.kind === 'date' && (
        <label className={configLabel}>
          <span>{label} on school calendar</span>
          <input className={configControl} type="date" value={value.date ?? ''} onChange={(event) => {
            onChange({ ...value, date: event.target.value || null })
          }} />
        </label>
      )}
      {(value?.kind === 'module_start' || value?.kind === 'module_end') && (
        <label className={configLabel}>
          <span>{label} module</span>
          <select className={configControl} value={value.module_id ?? ''} onChange={(event) => {
            onChange({ ...value, module_id: Number(event.target.value) || null })
          }}>
            <option value="">Choose an assigned module</option>
            {value.module_id && !draft.modules.some((mod) => mod.id === value.module_id) && (
              <option value={value.module_id}>Module unavailable</option>
            )}
            {draft.modules.map((mod) => <option value={mod.id} key={mod.id}>{mod.name}</option>)}
          </select>
        </label>
      )}
      {value?.kind === 'offset' && (
        <>
          <label className={configLabel}>
            <span>Reference for {label.toLowerCase()}</span>
            <select className={configControl} value={value.relative_to} onChange={(event) => {
              onChange({ ...value, relative_to: event.target.value as RelativeTo, phase_key: null })
            }}>
              {Object.entries(offsetDates).map(([kind, name]) => <option value={kind} key={kind}>{name}</option>)}
            </select>
          </label>
          {value.relative_to?.startsWith('phase_') && (
            <label className={configLabel}>
              <span>Reference phase for {label.toLowerCase()}</span>
              <select className={configControl} value={value.phase_key ?? ''} onChange={(event) => {
                onChange({ ...value, phase_key: event.target.value || null })
              }}>
                <option value="">Choose a phase</option>
                {value.phase_key && !draft.phase_bindings[value.phase_key] && <option value={value.phase_key}>Phase unavailable</option>}
                {Object.entries(draft.phase_bindings).map(([key, phase]) => <option value={key} key={key}>{phase.label}</option>)}
              </select>
            </label>
          )}
          <label className={configLabel}>
            <span>Days before (−) or after (+)</span>
            <input className={configControl} type="number" min={-3650} max={3650} value={value.days ?? ''} onChange={(event) => {
              const days = event.target.valueAsNumber
              onChange({ ...value, days: Number.isInteger(days) ? days : null })
            }} />
          </label>
        </>
      )}
    </div>
  )
}

export function CohortEmailPhaseEditor({
  draft, onChange,
}: {
  draft: EmailConfiguration
  onChange: (fields: Partial<EmailConfiguration>) => void
}) {
  const [phaseName, setPhaseName] = useState('')
  const phases = Object.entries(draft.phase_bindings)

  function addPhase() {
    const label = phaseName.trim()
    if (!label) return
    const stem = label.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 68) || 'phase'
    let key = stem
    for (let n = 2; Object.hasOwn(draft.phase_bindings, key); n++) key = `${stem}-${n}`
    onChange({ phase_bindings: { ...draft.phase_bindings, [key]: { label } } })
    setPhaseName('')
  }

  function changePhase(key: string, changes: Partial<Phase>) {
    onChange({ phase_bindings: { ...draft.phase_bindings, [key]: { ...draft.phase_bindings[key], ...changes } } })
  }

  function removePhase(key: string) {
    onChange({ phase_bindings: Object.fromEntries(phases.filter(([id]) => id !== key)) })
  }

  return (
    <section className={configSection} aria-labelledby="email-phases-heading">
      <div>
        <h3 id="email-phases-heading" className="font-bold text-ink">Phases and milestones</h3>
        <p className="mt-1 text-sm text-ink-secondary">Dates and sessions use the school calendar ({draft.school_time_zone}).</p>
      </div>
      {phases.map(([key, phase]) => {
        const dates = draft.resolved_phases[key]
        const sessionId = phase.session_office_hour_id
        const selectedModules = phase.progress_module_ids ?? []
        const missingModules = selectedModules.filter((id) => !draft.modules.some((mod) => mod.id === id))
        return (
          <fieldset key={key} className="min-w-0 space-y-3 rounded-xl border border-line p-3 sm:p-4">
            <legend className="max-w-full break-words px-1 text-sm font-bold text-ink">{phase.label || 'Unnamed phase'}</legend>
            <label className={configLabel}>
              <span>Phase name</span>
              <input className={configControl} required maxLength={120} value={phase.label} onChange={(event) => {
                changePhase(key, { label: event.target.value })
              }} />
            </label>
            <p className="break-all text-xs text-ink-muted">Phase key <code className="ml-1">{key}</code></p>
            <div className="grid min-w-0 gap-3 sm:grid-cols-2">
              <AnchorEditor label="Start date" value={phase.start_anchor} draft={draft} onChange={(start_anchor) => changePhase(key, { start_anchor })} />
              <AnchorEditor label="End date" value={phase.end_anchor} draft={draft} onChange={(end_anchor) => changePhase(key, { end_anchor })} />
            </div>
            {(dates?.start_date || dates?.end_date) && (
              <p className="text-sm text-ink-secondary">
                {dates.start_date && <>Saved start <time dateTime={dates.start_date}>{dates.start_date}</time></>}
                {dates.start_date && dates.end_date && <span> · </span>}
                {dates.end_date && <>Saved end <time dateTime={dates.end_date}>{dates.end_date}</time></>}
              </p>
            )}
            <label className={configLabel}>
              <span>Online session</span>
              <select className={configControl} value={sessionId ?? ''} onChange={(event) => {
                changePhase(key, { session_office_hour_id: Number(event.target.value) || null })
              }}>
                <option value="">No session selected</option>
                {sessionId && !draft.sessions.some((session) => session.id === sessionId) && <option value={sessionId}>Session unavailable</option>}
                {draft.sessions.map((session) => <option value={session.id} key={session.id}>{session.name} · {session.date}</option>)}
              </select>
            </label>
            <fieldset className="min-w-0">
              <legend className="text-sm font-semibold text-ink">Progress modules</legend>
              {draft.modules.length === 0 && <p className="mt-2 text-sm text-ink-muted">No modules are assigned to this cohort.</p>}
              <div className="grid gap-x-4 sm:grid-cols-2">
                {draft.modules.map((mod) => (
                  <label key={mod.id} className="flex min-h-11 min-w-0 items-center gap-2 text-sm text-ink">
                    <input className="shrink-0" type="checkbox" checked={selectedModules.includes(mod.id)} onChange={(event) => {
                      const ids = event.target.checked ? [...selectedModules, mod.id] : selectedModules.filter((id) => id !== mod.id)
                      changePhase(key, { progress_module_ids: ids })
                    }} />
                    <span className="min-w-0 break-words">{mod.name}</span>
                  </label>
                ))}
              </div>
              {missingModules.length > 0 && <Button variant="quiet" onClick={() => {
                changePhase(key, { progress_module_ids: selectedModules.filter((id) => !missingModules.includes(id)) })
              }}>Remove unavailable modules</Button>}
            </fieldset>
            <Button variant="quiet" onClick={() => removePhase(key)}>Remove phase</Button>
          </fieldset>
        )
      })}
      <div className="grid min-w-0 items-end gap-2 sm:grid-cols-[minmax(0,1fr)_auto]">
        <label className={configLabel}>
          <span>New phase name</span>
          <input className={configControl} value={phaseName} maxLength={120} onChange={(event) => setPhaseName(event.target.value)} />
        </label>
        <Button variant="secondary" disabled={!phaseName.trim()} onClick={addPhase}><Plus className="size-4" aria-hidden="true" />Add phase</Button>
      </div>
      <fieldset className="min-w-0">
        <legend className="text-sm font-bold text-ink">Field aliases</legend>
        <div className="mt-2 grid min-w-0 gap-3 sm:grid-cols-2">
          {Object.entries(aliases).map(([field, label]) => {
            const targets = field === 'live_start_date' || field === 'live_class_link'
              ? phases.map(([key, phase]) => [key, phase.label])
              : Object.entries(draft.roles).map(([key, role]) => [key, role.label])
            const target = draft.field_alias_bindings[field]
            const inherited = Object.hasOwn(draft.field_alias_bindings, field) ? null : draft.inherited_phase_alias_bindings?.[field]
            const inheritedName = targets.find(([key]) => key === inherited)?.[1] ?? 'Target unavailable'
            return (
              <label key={field} className={configLabel}>
                <span>{label}</span>
                <select className={configControl} value={inherited ? 'inherited:' : target ?? ''} onChange={(event) => {
                  onChange({ field_alias_bindings: { ...draft.field_alias_bindings, [field]: event.target.value || null } })
                }}>
                  <option value="">No binding</option>
                  {inherited && <option value="inherited:" disabled>{inheritedName} (inherited)</option>}
                  {target && !targets.some(([key]) => key === target) && <option value={target}>Target unavailable</option>}
                  {targets.map(([key, name]) => <option value={key} key={key}>{name}</option>)}
                </select>
              </label>
            )
          })}
        </div>
      </fieldset>
    </section>
  )
}
