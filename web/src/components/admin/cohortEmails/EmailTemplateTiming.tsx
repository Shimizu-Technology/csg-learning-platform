import { CHECKBOX, CONTROL, LABEL, type TemplateRules } from './templateAuthoring'

type Trigger = TemplateRules['trigger']
type Validity = TemplateRules['validity']
type Anchor = NonNullable<Trigger['anchor']>
type Weekday = NonNullable<Trigger['weekday']>

const TRIGGERS: Record<Trigger['kind'], string> = {
  manual: 'Manual',
  first_enrollment: 'First enrollment',
  date_offset: 'Days before or after a date',
  previous_weekday: 'Previous weekday before a date',
  next_weekday: 'Next weekday after a date',
  phase_weekday: 'Weekday in a phase week',
  personal_start: 'Days after personal start',
  certificate_issued: 'Certificate issued',
}
const ANCHORS: Record<Anchor, string> = {
  cohort_start: 'Cohort start',
  cohort_end: 'Cohort end',
  phase_start: 'Phase start',
  phase_end: 'Phase end',
}
const WEEKDAYS: Record<Weekday, string> = {
  monday: 'Monday', tuesday: 'Tuesday', wednesday: 'Wednesday', thursday: 'Thursday',
  friday: 'Friday', saturday: 'Saturday', sunday: 'Sunday',
}

function Options({ values }: { values: Record<string, string> }) {
  return Object.entries(values).map(([key, label]) => <option key={key} value={key}>{label}</option>)
}

function PhaseKey({ value, onChange }: { value: string; onChange: (value: string) => void }) {
  return (
    <label className={LABEL}>
      <span>Phase key</span>
      <input className={CONTROL} required maxLength={80} pattern="[a-z0-9][a-z0-9_\-]{0,79}"
        value={value} onChange={event => onChange(event.target.value)} />
    </label>
  )
}

function NumberField({ label, value, min, max, onChange }: {
  label: string; value?: number; min: number; max: number; onChange: (value: number | undefined) => void
}) {
  return (
    <label className={LABEL}>
      <span>{label}</span>
      <input type="number" className={CONTROL} required value={value ?? ''} min={min} max={max}
        onChange={event => {
          const next = event.currentTarget.valueAsNumber
          onChange(Number.isFinite(next) ? next : undefined)
        }} />
    </label>
  )
}

function RelativeDate({ anchor, phaseKey, onChange }: {
  anchor: Anchor; phaseKey?: string; onChange: (value: { anchor: Anchor; phase_key?: string }) => void
}) {
  return (
    <>
      <label className={LABEL}>
        <span>Date anchor</span>
        <select className={CONTROL} value={anchor} onChange={event => {
          const next = event.target.value as Anchor
          onChange({ anchor: next, phase_key: next.startsWith('phase_') ? phaseKey ?? '' : undefined })
        }}>
          <Options values={ANCHORS} />
        </select>
      </label>
      {anchor.startsWith('phase_') && <PhaseKey value={phaseKey ?? ''} onChange={phase_key => onChange({ anchor, phase_key })} />}
    </>
  )
}

function WeekdayInput({ weekday, onChange }: { weekday: Weekday; onChange: (value: Weekday) => void }) {
  return (
    <label className={LABEL}>
      <span>Weekday</span>
      <select className={CONTROL} value={weekday} onChange={event => onChange(event.target.value as Weekday)}>
        <Options values={WEEKDAYS} />
      </select>
    </label>
  )
}

// Switching between a dated start and a personal start keeps the chosen day offset.
function initialTrigger(kind: Trigger['kind'], current?: Trigger): Trigger {
  const offset = current?.offset_days
  switch (kind) {
    case 'date_offset': return { kind, anchor: 'cohort_start', offset_days: offset ?? 0 }
    case 'previous_weekday':
    case 'next_weekday': return { kind, anchor: 'cohort_start', weekday: 'monday' }
    case 'phase_weekday': return { kind, phase_key: '', week: 1, weekday: 'monday' }
    case 'personal_start': return { kind, event: 'purchase_fulfillment', offset_days: offset !== undefined && offset >= 0 ? offset : 3 }
    default: return { kind }
  }
}

function TriggerFields({ trigger, onChange }: { trigger: Trigger; onChange: (trigger: Trigger) => void }) {
  const relative = ['date_offset', 'previous_weekday', 'next_weekday'].includes(trigger.kind)
  return (
    <>
      <label className={LABEL}>
        <span>Trigger</span>
        <select className={CONTROL} value={trigger.kind}
          onChange={event => onChange(initialTrigger(event.target.value as Trigger['kind'], trigger))}>
          <Options values={TRIGGERS} />
        </select>
      </label>
      {relative && (
        <RelativeDate anchor={trigger.anchor ?? 'cohort_start'} phaseKey={trigger.phase_key}
          onChange={date => onChange({ ...trigger, ...date })} />
      )}
      {trigger.kind === 'phase_weekday' && (
        <>
          <PhaseKey value={trigger.phase_key ?? ''} onChange={phase_key => onChange({ ...trigger, phase_key })} />
          <NumberField label="Phase week" min={1} max={520} value={trigger.week}
            onChange={week => onChange({ ...trigger, week })} />
        </>
      )}
      {trigger.weekday && <WeekdayInput weekday={trigger.weekday} onChange={weekday => onChange({ ...trigger, weekday })} />}
      {trigger.kind === 'personal_start' && (
        <label className={LABEL}>
          <span>Personal start event</span>
          <select className={CONTROL} value={trigger.event}
            onChange={event => onChange({ ...trigger, event: event.target.value as Trigger['event'] })}>
            <option value="purchase_fulfillment">Purchase fulfillment</option>
            <option value="first_course_open">First course open</option>
          </select>
        </label>
      )}
      {(trigger.kind === 'date_offset' || trigger.kind === 'personal_start') && (
        <NumberField label={trigger.kind === 'personal_start' ? 'Days after start' : 'Day offset (negative for before)'}
          min={trigger.kind === 'personal_start' ? 0 : -3650} max={3650} value={trigger.offset_days}
          onChange={offset_days => onChange({ ...trigger, offset_days })} />
      )}
    </>
  )
}

function ValidityFields({ validity, onChange }: { validity: Validity; onChange: (validity: Validity) => void }) {
  return (
    <>
      <label className={LABEL}>
        <span>Send cutoff</span>
        <select className={CONTROL} value={validity.kind} onChange={event => {
          const kind = event.target.value as Validity['kind']
          if (kind === 'date_offset') onChange({ kind, anchor: 'cohort_start', offset_days: 0 })
          else if (kind === 'phase_week_end') onChange({ kind, phase_key: '', week: 1 })
          else onChange({ kind })
        }}>
          <option value="first_eligible_day">First eligible send day</option>
          <option value="date_offset">Relative date</option>
          <option value="phase_week_end">End of a phase week</option>
        </select>
      </label>
      {validity.kind === 'date_offset' && (
        <>
          <RelativeDate anchor={validity.anchor ?? 'cohort_start'} phaseKey={validity.phase_key}
            onChange={date => onChange({ ...validity, ...date })} />
          <NumberField label="Cutoff day offset" value={validity.offset_days} min={-3650} max={3650}
            onChange={offset_days => onChange({ ...validity, offset_days })} />
        </>
      )}
      {validity.kind === 'phase_week_end' && (
        <>
          <PhaseKey value={validity.phase_key ?? ''} onChange={phase_key => onChange({ ...validity, phase_key })} />
          <NumberField label="Cutoff phase week" value={validity.week} min={1} max={520}
            onChange={week => onChange({ ...validity, week })} />
        </>
      )}
    </>
  )
}

export function EmailTemplateTiming({ rules, onChange }: {
  rules: TemplateRules; onChange: (patch: Partial<TemplateRules>) => void
}) {
  return (
    <fieldset className="space-y-3 rounded-2xl border border-line p-4">
      <legend className="px-1 text-sm font-semibold text-ink">Timing</legend>
      <div className="grid gap-3 sm:grid-cols-2">
        <TriggerFields trigger={rules.trigger} onChange={trigger => onChange(trigger.kind === 'manual'
          ? { trigger, late_joiner_policy: 'skip', validity: { kind: 'first_eligible_day' } }
          : { trigger })} />
        {rules.trigger.kind !== 'manual' && (
          <>
            <label className={LABEL}>
              <span>Send window</span>
              <select className={CONTROL} value={rules.recipient_local_send_window ? 'recipient' : 'school'}
                onChange={event => onChange({ recipient_local_send_window: event.target.value === 'recipient' })}>
                <option value="recipient">Recipient’s local time</option>
                <option value="school">School time</option>
              </select>
            </label>
            <label className={CHECKBOX}>
              <input type="checkbox" className="size-4" checked={rules.late_joiner_policy === 'catch_up'}
                onChange={event => onChange({ late_joiner_policy: event.target.checked ? 'catch_up' : 'skip' })} />
              Catch up late joiners
            </label>
            <ValidityFields validity={rules.validity} onChange={validity => onChange({ validity })} />
          </>
        )}
      </div>
    </fieldset>
  )
}
