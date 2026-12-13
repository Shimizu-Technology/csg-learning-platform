import { useState } from 'react'
import { ArrowDown, ArrowUp, Plus, Trash2 } from 'lucide-react'
import { Button } from '../../../components/ui/Button'
import type { components } from '../../../types/api.generated'

export type EmailDefaults = components['schemas']['ClassTemplateEmailDefaults']
export type EmailOptions = NonNullable<components['schemas']['ClassTemplateLibrary']['email']>
type Option = components['schemas']['ClassTemplateEmailOption']
type Trigger = Option['trigger']
type Phase = EmailDefaults['phase_bindings'][string]
type Anchor = NonNullable<Phase['start_anchor']>
type Delivery = components['schemas']['ClassTemplateDefaults']['course_delivery']

export const EMPTY_EMAIL_DEFAULTS: EmailDefaults = { sequence: [], phase_bindings: {}, roles: {} }

const control = 'app-control mt-1 min-h-11 w-full'
const label = 'block min-w-0 break-words text-sm font-semibold text-ink-secondary'
const anchorLabels: Record<Exclude<Anchor['kind'], 'date'>, string> = {
  cohort_start: 'Cohort start', cohort_end: 'Cohort end',
  module_start: 'First teaching day of a module', module_end: 'Last teaching day of a module',
  offset: 'Days from a cohort or phase date',
}
const relativeLabels = { cohort_start: 'Cohort start', cohort_end: 'Cohort end', phase_start: 'Phase start', phase_end: 'Phase end' }
const variantLabels = { not_started: 'hasn’t started', started: 'already started' }

function plural(count: number, word: string) {
  return `${count} ${word}${count === 1 ? '' : 's'}`
}

export function triggerLabel(trigger: Trigger, phases: EmailDefaults['phase_bindings']) {
  const phase = trigger.phase_key ? (Object.hasOwn(phases, trigger.phase_key) ? phases[trigger.phase_key]?.label : undefined) ?? trigger.phase_key : ''
  const anchor = trigger.anchor?.startsWith('phase_')
    ? `${phase} ${trigger.anchor === 'phase_start' ? 'start' : 'end'}`
    : trigger.anchor === 'cohort_end' ? 'cohort end' : 'cohort start'
  const offset = trigger.offset_days ?? 0
  switch (trigger.kind) {
    case 'date_offset':
      return offset === 0 ? `On ${anchor}` : `${plural(Math.abs(offset), 'day')} ${offset < 0 ? 'before' : 'after'} ${anchor}`
    case 'previous_weekday': return `Previous ${trigger.weekday} before ${anchor}`
    case 'next_weekday': return `Next ${trigger.weekday} after ${anchor}`
    case 'phase_weekday': return `${trigger.weekday} of week ${trigger.week} in ${phase}`
    case 'personal_start': {
      const event = trigger.event === 'first_course_open' ? 'first course open' : 'purchase'
      return offset === 0 ? `On the day of each learner’s ${event}` : `${plural(offset, 'day')} after each learner’s ${event}`
    }
    case 'first_enrollment': return 'First qualifying enrollment'
    case 'certificate_issued': return 'Certificate issued'
    case 'manual': return 'Sent by staff'
  }
}

function usesCohortDates(trigger: Trigger) {
  return ['date_offset', 'previous_weekday', 'next_weekday', 'phase_weekday'].includes(trigger.kind)
}

function phaseKeyFor(name: string, taken: Record<string, unknown>) {
  const stem = name.toLowerCase().replace(/[^a-z0-9_]+/g, '-').replace(/^[-_]+|[-_]+$/g, '').slice(0, 68) || 'phase'
  let key = stem
  for (let n = 2; Object.hasOwn(taken, key); n++) key = `${stem}-${n}`
  return key
}

// Entry keys identify a slot in the sequence and must stay distinct, even after an
// email is replaced in place and the original email is added again.
export function entryKeyFor(templateKey: string, sequence: EmailDefaults['sequence'], skip?: number) {
  const taken = new Set(sequence.filter((_, i) => i !== skip).map(entry => entry.key))
  const stem = templateKey.slice(0, 76)
  let key = templateKey
  for (let n = 2; taken.has(key); n++) key = `${stem}-${n}`
  return key
}

type ModuleAnchor = Anchor & { kind: 'module_start' | 'module_end' }

function isModuleAnchor(anchor: Phase['start_anchor']): anchor is ModuleAnchor {
  return anchor?.kind === 'module_start' || anchor?.kind === 'module_end'
}

export function sanitizeEmailPhaseModules(
  phaseBindings: EmailDefaults['phase_bindings'],
  restoreFrom?: EmailDefaults['phase_bindings'],
): EmailDefaults['phase_bindings'] {
  return Object.fromEntries(
    Object.entries(phaseBindings).map(([key, phase]) => {
      const saved = restoreFrom && Object.hasOwn(restoreFrom, key) ? restoreFrom[key] : undefined
      const cleanBoundary = (
        anchor: Phase['start_anchor'],
        savedAnchor: Phase['start_anchor'],
      ): Phase['start_anchor'] => {
        if (!isModuleAnchor(anchor)) return anchor
        const restoredId = isModuleAnchor(savedAnchor) && savedAnchor.kind === anchor.kind
          ? savedAnchor.module_id ?? null
          : null
        return { ...anchor, module_id: restoredId }
      }
      const next: Phase = {
        ...phase,
        ...(phase.start_anchor !== undefined ? { start_anchor: cleanBoundary(phase.start_anchor, saved?.start_anchor) } : {}),
        ...(phase.end_anchor !== undefined ? { end_anchor: cleanBoundary(phase.end_anchor, saved?.end_anchor) } : {}),
      }
      if (Object.hasOwn(phase, 'progress_module_ids')) {
        next.progress_module_ids = saved?.progress_module_ids ? [...saved.progress_module_ids] : []
      }
      return [key, next]
    }),
  )
}

function repairUnavailablePhaseModules(
  bindings: EmailDefaults['phase_bindings'],
  modules: { id: number }[],
) {
  const included = new Set(modules.map(module => module.id))
  const unavailable = (anchor: Phase['start_anchor']) =>
    isModuleAnchor(anchor) && anchor.module_id != null && !included.has(anchor.module_id)
  let changed = false
  const repaired = Object.fromEntries(Object.entries(bindings).map(([key, phase]) => {
    const clearStart = unavailable(phase.start_anchor)
    const clearEnd = unavailable(phase.end_anchor)
    const progress = phase.progress_module_ids?.filter(id => included.has(id))
    const clearProgress = progress?.length !== phase.progress_module_ids?.length
    if (!clearStart && !clearEnd && !clearProgress) return [key, phase]

    changed = true
    return [key, {
      ...phase,
      ...(clearStart ? { start_anchor: null } : {}),
      ...(clearEnd ? { end_anchor: null } : {}),
      ...(clearProgress ? { progress_module_ids: progress } : {}),
    }]
  }))
  return changed ? repaired : null
}

export function ClassTemplateEmailSection({ value, options, delivery, modules, modulesReady, onRemovePhase, onChange }: {
  value: EmailDefaults | undefined
  options: EmailOptions
  delivery: Delivery
  modules: { id: number; name: string }[]
  modulesReady: boolean
  onRemovePhase?: (key: string) => void
  onChange: (value: EmailDefaults) => void
}) {
  const email = value ?? EMPTY_EMAIL_DEFAULTS
  const [toAdd, setToAdd] = useState('')
  const [phaseName, setPhaseName] = useState('')
  const selectable = options.templates.filter(option => option.selectable)
  const unused = selectable.filter(option => !email.sequence.some(entry => entry.template_key === option.template_key))
  const selectedToAdd = unused.some(option => String(option.id) === toAdd) ? toAdd : ''
  const selected = email.sequence.map(entry => options.templates.find(option => option.id === entry.template_version_id))
  const selfPaced = delivery === 'self_paced'
  const phases = Object.entries(email.phase_bindings)
  const repairedPhases = selfPaced && modulesReady ? repairUnavailablePhaseModules(email.phase_bindings, modules) : null
  const neededPhases = [...new Set(selected.flatMap(option => option?.trigger.phase_key ? [option.trigger.phase_key] : []))]
  const missingPhases = neededPhases.filter(key => !Object.hasOwn(email.phase_bindings, key))
  const dateBased = selected.filter((option): option is Option => !!option && usesCohortDates(option.trigger))
  const roleKeys = [...new Set([
    ...Object.keys(options.roles), ...Object.keys(email.roles),
    ...selected.flatMap(option => option?.signer_role_key ? [option.signer_role_key] : []),
  ])].filter(key => key !== 'school')
  const change = (fields: Partial<EmailDefaults>) => onChange({ ...email, ...fields })
  const setSequence = (sequence: EmailDefaults['sequence']) => change({ sequence })

  function pick(versionId: string, index?: number) {
    const pool = index === undefined ? unused : options.templates
    const option = pool.find(row => row.id === Number(versionId))
    if (!option) {
      if (index === undefined) setToAdd('')
      return
    }
    const existing = index === undefined ? undefined : email.sequence[index]
    const key = existing && existing.template_key === option.template_key
      ? existing.key
      : entryKeyFor(option.template_key, email.sequence, index)
    const entry = { key, template_key: option.template_key, template_version_id: option.id, variant_overrides: {} }
    if (index === undefined) {
      setSequence([...email.sequence, entry])
      setToAdd('')
    } else {
      const pendingAdd = unused.find(row => String(row.id) === toAdd)
      if (String(option.id) === toAdd || pendingAdd?.template_key === option.template_key) setToAdd('')
      setSequence(email.sequence.map((row, i) => i === index ? entry : row))
    }
  }

  function move(index: number, direction: -1 | 1) {
    const sequence = [...email.sequence]
    const [entry] = sequence.splice(index, 1)
    sequence.splice(index + direction, 0, entry)
    setSequence(sequence)
  }

  function changePhase(key: string, phase: Phase) {
    change({ phase_bindings: { ...email.phase_bindings, [key]: phase } })
  }

  function setRole(key: string, role: { label: string; title?: string } | null) {
    const roles = { ...email.roles }
    if (role) roles[key] = role
    else delete roles[key]
    change({ roles })
  }

  return <div className="space-y-5">
    <p className="text-sm text-ink-secondary">
      New and copied cohorts start with these emails as a draft. Each cohort chooses its own signers and approves its own schedule before anything is sent.
    </p>

    <fieldset className="min-w-0 space-y-3">
      <legend className="text-sm font-bold text-ink">Emails in order</legend>
      {email.sequence.length === 0 && <p className="text-sm text-ink-muted">No emails selected for this template.</p>}
      {email.sequence.length > 0 && <ol className="space-y-3">
        {email.sequence.map((entry, index) => {
          const option = selected[index]
          const choices = option && !option.selectable ? [option, ...selectable] : selectable
          return <li key={entry.key} className="min-w-0 space-y-2 rounded-xl border border-line p-3">
            <div className="grid min-w-0 gap-2 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-end">
              <label className={label}>Email {index + 1}
                <select className={control} value={option?.id ?? ''} onChange={event => pick(event.target.value, index)}>
                  {!option && <option value="" disabled>Version unavailable</option>}
                  {choices.filter(row => row.template_key === entry.template_key || !email.sequence.some(other => other.template_key === row.template_key))
                    .map(row => <option key={row.id} value={row.id}>{row.name} · Version {row.version}</option>)}
                </select>
              </label>
              <div className="flex gap-1">
                <Button variant="quiet" className="w-11 px-0" aria-label={`Move email ${index + 1} up`} disabled={index === 0} onClick={() => move(index, -1)}>
                  <ArrowUp className="size-4" aria-hidden="true" />
                </Button>
                <Button variant="quiet" className="w-11 px-0" aria-label={`Move email ${index + 1} down`} disabled={index === email.sequence.length - 1} onClick={() => move(index, 1)}>
                  <ArrowDown className="size-4" aria-hidden="true" />
                </Button>
                <Button variant="quiet" className="w-11 px-0" aria-label={`Remove email ${index + 1}`} onClick={() => setSequence(email.sequence.filter((_, i) => i !== index))}>
                  <Trash2 className="size-4" aria-hidden="true" />
                </Button>
              </div>
            </div>
            {option && <p className="text-sm text-ink-secondary">
              {triggerLabel(option.trigger, email.phase_bindings)}
              {selfPaced && usesCohortDates(option.trigger) && ' · Uses cohort dates, not each learner’s start'}
            </p>}
            {option?.variants.map(variant => <label key={variant.key} className="flex min-h-11 items-center gap-2 text-sm text-ink">
              <input type="checkbox" className="size-4 shrink-0" checked={Object.hasOwn(entry.variant_overrides, variant.key) ? entry.variant_overrides[variant.key] : variant.enabled} onChange={event => {
                const variant_overrides = { ...entry.variant_overrides, [variant.key]: event.target.checked }
                setSequence(email.sequence.map((row, i) => i === index ? { ...row, variant_overrides } : row))
              }} />
              Include the version for learners who {variantLabels[variant.progress_filter]}
            </label>)}
          </li>
        })}
      </ol>}
      <div className="grid min-w-0 items-end gap-2 sm:grid-cols-[minmax(0,1fr)_auto]">
        <label className={label}>Email to add
          <select className={control} value={selectedToAdd} onChange={event => setToAdd(event.target.value)}>
            <option value="">{unused.length ? 'Choose an email' : 'No more library emails'}</option>
            {unused.map(row => <option key={row.id} value={row.id}>{row.name} · Version {row.version}</option>)}
          </select>
        </label>
        <Button variant="secondary" disabled={!selectedToAdd} onClick={() => pick(selectedToAdd)}><Plus className="size-4" aria-hidden="true" />Add email</Button>
      </div>
    </fieldset>

    {selfPaced ? <div role="group" aria-labelledby="template-email-timing" className="space-y-2 rounded-xl border border-line p-3">
      <h4 id="template-email-timing" className="text-sm font-bold text-ink">Self-paced timing</h4>
      <p className="text-sm text-ink-secondary">
        Emails that follow a learner’s start count from that learner’s purchase or first course open. Cohort dates and phases apply only to emails that use them.
      </p>
      {dateBased.length > 0 && <p className="text-sm text-warning-ink">
        {dateBased.map(option => option.name).join(', ')} {dateBased.length === 1 ? 'uses' : 'use'} cohort dates. Choose an email that follows each learner’s start, or review the date on each cohort.
      </p>}
      {phases.length > 0 && <p className="text-sm text-ink-muted">{plural(phases.length, 'phase')} saved for live delivery {phases.length === 1 ? 'stays' : 'stay'} with the template.</p>}
      {repairedPhases && <div className="space-y-1">
        <p className="text-sm text-warning-ink">Saved live phases reference modules that this template no longer includes.</p>
        <Button variant="quiet" onClick={() => change({ phase_bindings: repairedPhases })}>Clear unavailable module selections</Button>
      </div>}
    </div> : <fieldset className="min-w-0 space-y-3">
      <legend className="text-sm font-bold text-ink">Email phases</legend>
      <p className="text-sm text-ink-secondary">Each cohort’s dates come from its own start, end and module schedule. Calendar dates and sessions are chosen on each cohort.</p>
      {missingPhases.length > 0 && <p className="text-sm text-warning-ink">Selected emails also use {missingPhases.join(', ')}. Add a phase with that key or choose it on each cohort.</p>}
      {phases.map(([key, phase]) => {
        const selectedModules = phase.progress_module_ids ?? []
        const missingModules = selectedModules.filter(id => !modules.some(mod => mod.id === id))
        return <fieldset key={key} className="min-w-0 space-y-3 rounded-xl border border-line p-3">
          <legend className="max-w-full break-words px-1 text-sm font-bold">{phase.label || 'Unnamed phase'}</legend>
          <label className={label}>Phase name
            <input className={control} required maxLength={120} value={phase.label} onChange={event => changePhase(key, { ...phase, label: event.target.value })} />
          </label>
          <p className="break-all text-xs text-ink-muted">Phase key <code className="ml-1">{key}</code></p>
          <div className="grid min-w-0 gap-3 sm:grid-cols-2">
            <AnchorField name="Start date" value={phase.start_anchor} phases={email.phase_bindings} modules={modules} onChange={start_anchor => changePhase(key, { ...phase, start_anchor })} />
            <AnchorField name="End date" value={phase.end_anchor} phases={email.phase_bindings} modules={modules} onChange={end_anchor => changePhase(key, { ...phase, end_anchor })} />
          </div>
          {(modules.length > 0 || missingModules.length > 0) && <fieldset className="min-w-0">
            <legend className="text-sm font-semibold text-ink-secondary">Progress modules</legend>
            {modules.length > 0 && <div className="grid gap-x-4 sm:grid-cols-2">
              {modules.map(mod => <label key={mod.id} className="flex min-h-11 min-w-0 items-center gap-2 text-sm text-ink">
                <input type="checkbox" className="size-4 shrink-0" checked={selectedModules.includes(mod.id)} onChange={event => {
                  changePhase(key, { ...phase, progress_module_ids: event.target.checked ? [...selectedModules, mod.id] : selectedModules.filter(id => id !== mod.id) })
                }} />
                <span className="min-w-0 break-words">{mod.name}</span>
              </label>)}
            </div>}
            {missingModules.length > 0 && <div className="mt-2 space-y-1">
              <p className="text-sm text-warning-ink">{plural(missingModules.length, 'selected module')} {missingModules.length === 1 ? 'is' : 'are'} not included in this template.</p>
              <Button variant="quiet" onClick={() => {
                changePhase(key, { ...phase, progress_module_ids: selectedModules.filter(id => !missingModules.includes(id)) })
              }}>Remove unavailable modules</Button>
            </div>}
          </fieldset>}
          <Button variant="quiet" onClick={() => {
            onRemovePhase?.(key)
            change({ phase_bindings: Object.fromEntries(phases.filter(([id]) => id !== key)) })
          }}>Remove phase</Button>
        </fieldset>
      })}
      <div className="grid min-w-0 items-end gap-2 sm:grid-cols-[minmax(0,1fr)_auto]">
        <label className={label}>New phase name
          <input className={control} maxLength={120} value={phaseName} onChange={event => setPhaseName(event.target.value)} />
        </label>
        <Button variant="secondary" disabled={!phaseName.trim()} onClick={() => {
          const name = phaseName.trim()
          changePhase(phaseKeyFor(name, email.phase_bindings), { label: name, start_anchor: null, end_anchor: null })
          setPhaseName('')
        }}><Plus className="size-4" aria-hidden="true" />Add phase</Button>
      </div>
    </fieldset>}

    <fieldset className="min-w-0 space-y-3">
      <legend className="text-sm font-bold text-ink">Sender roles</legend>
      <p className="text-sm text-ink-secondary">Titles shown under each signer’s name. Leave a title blank to use the school default.</p>
      <div className="grid min-w-0 gap-3 sm:grid-cols-2">
        {roleKeys.map(key => {
          const school = Object.hasOwn(options.roles, key) ? options.roles[key] : undefined
          const role = Object.hasOwn(email.roles, key) ? email.roles[key] : undefined
          const name = role?.label ?? school?.label ?? ''
          return <div key={key} className="min-w-0 space-y-2 rounded-xl border border-line p-3">
            {school ? <p className="break-words text-sm font-semibold text-ink">{school.label}</p> : <label className={label}>Role name
              <input className={control} required maxLength={120} value={name} onChange={event => setRole(key, { label: event.target.value, ...(role?.title ? { title: role.title } : {}) })} />
            </label>}
            <label className={label}>Title on emails
              <input className={control} maxLength={120} aria-label={`Title on emails for ${name || key}`} value={role?.title ?? ''} placeholder={school?.title ?? ''} onChange={event => {
                const title = event.target.value
                const keepsLabelOverride = Boolean(school && role?.label && role.label !== school.label)
                if (!title && school && !keepsLabelOverride) setRole(key, null)
                else setRole(key, { label: name || key, ...(title ? { title } : {}) })
              }} />
            </label>
          </div>
        })}
      </div>
    </fieldset>
  </div>
}

function AnchorField({ name, value, phases, modules, onChange }: {
  name: string
  value: Anchor | null | undefined
  phases: EmailDefaults['phase_bindings']
  modules: { id: number; name: string }[]
  onChange: (anchor: Anchor | null) => void
}) {
  return <div className="min-w-0 space-y-2">
    <label className={label}>{name}
      <select className={control} value={value?.kind ?? ''} onChange={event => {
        const kind = event.target.value as Anchor['kind'] | ''
        if (kind === 'offset') onChange({ kind, relative_to: 'cohort_start', days: 0 })
        else if (kind === 'module_start' || kind === 'module_end') onChange({ kind, module_id: null })
        else onChange(kind ? { kind } : null)
      }}>
        <option value="">Choose on each cohort</option>
        {value?.kind === 'date' && <option value="date">School calendar date</option>}
        {Object.entries(anchorLabels).map(([kind, text]) => <option key={kind} value={kind}>{text}</option>)}
      </select>
    </label>
    {(value?.kind === 'module_start' || value?.kind === 'module_end') && <label className={label}>{`${name} module`}
      <select className={control} value={value.module_id ?? ''} onChange={event => onChange({ ...value, module_id: Number(event.target.value) || null })}>
        <option value="">Choose an included module</option>
        {value.module_id && !modules.some(mod => mod.id === value.module_id) && <option value={value.module_id}>Module unavailable</option>}
        {modules.map(mod => <option key={mod.id} value={mod.id}>{mod.name}</option>)}
      </select>
    </label>}
    {value?.kind === 'offset' && <>
      <label className={label}>{`Reference for ${name.toLowerCase()}`}
        <select className={control} value={value.relative_to} onChange={event => onChange({ ...value, relative_to: event.target.value as NonNullable<Anchor['relative_to']>, phase_key: null })}>
          {Object.entries(relativeLabels).map(([kind, text]) => <option key={kind} value={kind}>{text}</option>)}
        </select>
      </label>
      {value.relative_to?.startsWith('phase_') && <label className={label}>Reference phase
        <select className={control} value={value.phase_key ?? ''} onChange={event => onChange({ ...value, phase_key: event.target.value || null })}>
          <option value="">Choose a phase</option>
          {value.phase_key && !Object.hasOwn(phases, value.phase_key) && <option value={value.phase_key}>Phase unavailable</option>}
          {Object.entries(phases).map(([key, phase]) => <option key={key} value={key}>{phase.label}</option>)}
        </select>
      </label>}
      <label className={label}>Days before (−) or after (+)
        <input className={control} type="number" min={-3650} max={3650} step={1} value={value.days ?? ''} onChange={event => {
          const days = event.target.valueAsNumber
          onChange({ ...value, days: Number.isInteger(days) ? days : null })
        }} />
      </label>
    </>}
  </div>
}
