import { useEffect, useId, useRef, useState, type FormEvent } from 'react'
import { Button } from '../../ui/Button'
import { api } from '../../../lib/api'
import { EmailTemplateTiming } from './EmailTemplateTiming'
import {
  CATEGORY_LABELS, CHECKBOX, CONTROL, LABEL, initialTemplate,
  type MergeFields, type SchoolDefaults, type TemplateIssue, type TemplateRules, type TemplateVersion,
} from './templateAuthoring'

type Copy = { subject: string; body: string }
type Variant = TemplateRules['variants'][number]
type Audience = TemplateRules['audience']

function CopyFields({ copy, fields, subjectLabel = 'Subject', bodyLabel = 'Body', required = true, onChange }: {
  copy: Copy; fields: MergeFields; subjectLabel?: string; bodyLabel?: string; required?: boolean;
  onChange: (change: Partial<Copy>) => void
}) {
  const [field, setField] = useState('')
  const subject = useRef<HTMLInputElement>(null)
  const body = useRef<HTMLTextAreaElement>(null)
  const signoffHelp = useId()

  function insert(target: keyof Copy) {
    const input = target === 'subject' ? subject.current : body.current
    if (!input || !field) return
    const content = copy[target]
    const start = input.selectionStart ?? content.length
    const end = input.selectionEnd ?? start
    const token = `{${field}}`
    const updated = content.slice(0, start) + token + content.slice(end)
    if (updated.length > input.maxLength) return
    onChange({ [target]: updated })
    requestAnimationFrame(() => {
      input.focus()
      input.setSelectionRange(start + token.length, start + token.length)
    })
  }

  return (
    <div className="min-w-0 space-y-3">
      <label className={LABEL}>
        <span>{subjectLabel}</span>
        <input ref={subject} className={CONTROL} required={required} maxLength={300} value={copy.subject}
          onChange={event => onChange({ subject: event.target.value })} />
      </label>
      <label className={LABEL}>
        <span>{bodyLabel}</span>
        <textarea ref={body} aria-describedby={signoffHelp} className={`${CONTROL} min-h-28 resize-y py-2`} required={required} maxLength={40000} value={copy.body}
          onChange={event => onChange({ body: event.target.value })} />
      </label>
      <p id={signoffHelp} className="text-sm text-ink-secondary">
        The sender’s signature is added at the end unless the last non-blank line contains {'{sender_name} or {sender_title}'}.
      </p>
      <div className="grid items-end gap-2 sm:grid-cols-[minmax(0,1fr)_auto_auto]">
        <label className={LABEL}>
          <span>Merge field</span>
          <select className={CONTROL} value={field} onChange={event => setField(event.target.value)}>
            <option value="">Choose a field</option>
            {fields.map(({ key, label }) => <option key={key} value={key}>{label}</option>)}
          </select>
        </label>
        <div className="grid grid-cols-2 gap-2 sm:contents">
          <Button size="sm" variant="secondary" disabled={!field} onClick={() => insert('subject')}>Insert in subject</Button>
          <Button size="sm" variant="secondary" disabled={!field} onClick={() => insert('body')}>Insert in body</Button>
        </div>
      </div>
    </div>
  )
}

function Category({ value, onChange }: { value: TemplateRules['category']; onChange: (value: TemplateRules['category']) => void }) {
  return (
    <label className={LABEL}>
      <span>Message category</span>
      <select className={CONTROL} value={value} onChange={event => onChange(event.target.value as TemplateRules['category'])}>
        {Object.entries(CATEGORY_LABELS).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
      </select>
    </label>
  )
}

const EVENT_TRIGGERS = new Set<TemplateRules['trigger']['kind']>([
  'first_enrollment',
  'personal_start',
  'certificate_issued',
])

function AudienceFields({ rules, onChange }: {
  rules: TemplateRules; onChange: (patch: Partial<TemplateRules>) => void
}) {
  const { audience, progress_scope } = rules
  const eventTrigger = EVENT_TRIGGERS.has(rules.trigger.kind)
  const choices = [
    ['students', 'Students'], ['staff', 'Staff'], ['include_pending_students', 'Include pending students'],
  ] as const

  return (
    <fieldset className="space-y-3 rounded-2xl border border-line p-4">
      <legend className="px-1 text-sm font-semibold text-ink">Audience</legend>
      <div className="flex flex-wrap gap-x-4">
        {choices.map(([key, label]) => {
          const disabled = key === 'staff' && eventTrigger && !audience.staff
          return (
            <label key={key} className={`${CHECKBOX}${disabled ? ' opacity-60' : ''}`}>
              <input type="checkbox" className="size-4" checked={audience[key]} disabled={disabled}
                onChange={event => onChange({ audience: { ...audience, [key]: event.target.checked } })} />
              {label}
            </label>
          )
        })}
      </div>
      {eventTrigger && (
        <p className="text-sm text-ink-secondary">
          Event-triggered emails only send to learners, not staff.
        </p>
      )}
      <div className="grid gap-3 sm:grid-cols-2">
        <label className={LABEL}>
          <span>Progress filter</span>
          <select className={CONTROL} value={audience.progress_filter ?? ''} onChange={event => {
            const progress_filter = (event.target.value || undefined) as Audience['progress_filter']
            const threshold_percent = progress_filter === 'below_threshold' ? audience.threshold_percent ?? 50 : undefined
            onChange({ audience: { ...audience, progress_filter, threshold_percent } })
          }}>
            <option value="">Any progress</option>
            <option value="not_started">Hasn’t started</option>
            <option value="started">Already started</option>
            <option value="below_threshold">Below a completion threshold</option>
          </select>
        </label>
        {audience.progress_filter === 'below_threshold' && (
          <label className={LABEL}>
            <span>Completion threshold (%)</span>
            <input type="number" required className={CONTROL} min={1} max={100} value={audience.threshold_percent ?? 50}
              onChange={event => onChange({ audience: { ...audience, threshold_percent: Number(event.target.value) } })} />
          </label>
        )}
        <label className={LABEL}>
          <span>Progress scope</span>
          <select className={CONTROL} value={progress_scope.kind} onChange={event => onChange({
            progress_scope: event.target.value === 'phase' ? { kind: 'phase', phase_key: '' } : { kind: 'cohort' },
          })}>
            <option value="cohort">Cohort</option>
            <option value="phase">Phase</option>
          </select>
        </label>
        {progress_scope.kind === 'phase' && (
          <label className={LABEL}>
            <span>Progress phase key</span>
            <input className={CONTROL} required maxLength={80} value={progress_scope.phase_key}
              onChange={event => onChange({ progress_scope: { kind: 'phase', phase_key: event.target.value } })} />
          </label>
        )}
      </div>
    </fieldset>
  )
}

const BRANCHES = [
  ['not_started', 'Hasn’t started'],
  ['started', 'Already started'],
] as const

function Variants({ variants, fields, onChange }: {
  variants: Variant[]; fields: MergeFields; onChange: (variants: Variant[]) => void
}) {
  return (
    <fieldset className="space-y-3 rounded-2xl border border-line p-4">
      <legend className="px-1 text-sm font-semibold text-ink">Message variants</legend>
      <p className="text-sm text-ink-secondary">A matching variant replaces the main message. Turn off a variant to skip its group.</p>
      {BRANCHES.map(([condition, label]) => {
        const variant = variants.find(item => item.progress_filter === condition)
        if (!variant) {
          return (
            <Button key={condition} size="sm" variant="secondary" className="mr-2" onClick={() => onChange([
              ...variants, {
                key: crypto.randomUUID(), progress_filter: condition, enabled: true,
                category: condition === 'started' ? 'optional' : 'required_logistics', subject: '', body: '',
              },
            ])}>
              Add variant for {condition === 'started' ? 'students who started' : 'students who haven’t started'}
            </Button>
          )
        }
        const update = (patch: Partial<Variant>) => onChange(variants.map(item => item.key === variant.key ? { ...variant, ...patch } : item))
        return (
          <fieldset key={condition} className="min-w-0 space-y-3 rounded-xl border border-line p-3">
            <legend className="px-1 text-sm font-semibold text-ink">{label}</legend>
            <label className={CHECKBOX}>
              <input type="checkbox" className="size-4" checked={variant.enabled} onChange={event => update({ enabled: event.target.checked })} />
              Use this variant
            </label>
            <CopyFields copy={variant} fields={fields} subjectLabel="Variant subject" bodyLabel="Variant body"
              required={variant.enabled} onChange={update} />
            <Category value={variant.category} onChange={category => update({ category })} />
            <Button size="sm" variant="quiet" onClick={() => onChange(variants.filter(item => item.key !== variant.key))}>Remove variant</Button>
          </fieldset>
        )
      })}
    </fieldset>
  )
}

function FallbackFields({ values, fields, open, onToggle, onChange }: {
  values: TemplateRules['fields']; fields: MergeFields; open: boolean; onToggle: (open: boolean) => void
  onChange: (fields: TemplateRules['fields']) => void
}) {
  const [key, setKey] = useState('')
  return (
    <details open={open} onToggle={event => onToggle(event.currentTarget.open)} className="rounded-2xl border border-line px-4">
      <summary className="min-h-11 cursor-pointer py-3 text-sm font-semibold text-ink">Optional field fallbacks</summary>
      <div className="space-y-3 pb-4">
        {Object.entries(values).map(([field, fallback]) => (
          <div key={field} className="flex flex-wrap items-end gap-2">
            <label className={`${LABEL} flex-1 break-all`}>
              <span>{fields.find(item => item.key === field)?.label ?? field}</span>
              <input className={CONTROL} value={fallback} maxLength={2000} required
                onChange={event => onChange({ ...values, [field]: event.target.value })} />
            </label>
            <Button size="sm" variant="quiet" aria-label={`Remove fallback for ${field}`}
              onClick={() => onChange(Object.fromEntries(Object.entries(values).filter(([item]) => item !== field)))}>
              Remove
            </Button>
          </div>
        ))}
        <div className="flex flex-wrap items-end gap-2">
          <label className={`${LABEL} flex-1`}>
            <span>Field needing a fallback</span>
            <select className={CONTROL} value={key} onChange={event => setKey(event.target.value)}>
              <option value="">Choose a field</option>
              {fields.filter(field => !(field.key in values)).map(field => <option value={field.key} key={field.key}>{field.label}</option>)}
            </select>
          </label>
          <Button size="sm" variant="secondary" disabled={!key} onClick={() => {
            onChange({ ...values, [key]: '' })
            setKey('')
          }}>Add fallback</Button>
        </div>
      </div>
    </details>
  )
}

const MERGE_FIELD = /\{([^{}\r\n]*)\}/g

/**
 * Title fields the chosen sender can never fill. The School sender signs with the school's name and the
 * School role's title, so without that title {sender_title} is always empty, and a preview or send of
 * this template is refused until it has a fallback. Staff titles can come from each cohort's signer, so
 * only the School sender is known here.
 */
function unfillableSenderFields(entry: ReturnType<typeof initialTemplate>, roles: SchoolDefaults['roles']) {
  if (roles.school?.title?.trim()) return []
  const copies = [entry, ...entry.rules.variants.filter(variant => variant.enabled)]
  const used = new Set(copies.flatMap(copy => [...`${copy.subject}\n${copy.body}`.matchAll(MERGE_FIELD)].map(match => match[1])))
  const candidates = [...(entry.rules.signer_role_key === 'school' ? ['sender_title'] : []), 'role.school.title']
  return candidates.filter(field => used.has(field) && !entry.rules.fields[field]?.trim())
}

function IssueList({ issues, warning = false }: { issues: TemplateIssue[]; warning?: boolean }) {
  if (issues.length === 0) return null

  const label = (path: string) => {
    if (path === 'subject') return 'Subject'
    if (path === 'body') return 'Body'
    if (path.startsWith('variants.')) return path.endsWith('.subject') ? 'Variant subject' : 'Variant body'
    if (path.startsWith('fields.')) return 'Fallback'
    return null
  }

  const tone = warning ? 'border-warning-line bg-warning-soft text-warning-ink' : 'border-danger-line bg-danger-soft text-danger-ink'
  return (
    <div role="status" className={`space-y-1 rounded-xl border p-3 text-sm ${tone}`}>
      <p className="font-semibold">{warning ? 'Scheduling warning' : 'Fix before using this template in an email schedule'}</p>
      <ul className="list-disc space-y-1 pl-5">
        {issues.map(issue => (
          <li key={`${issue.path}-${issue.code}-${issue.message}`} className="break-words">
            {label(issue.path) && <strong>{label(issue.path)}. </strong>}{issue.message}
          </li>
        ))}
      </ul>
    </div>
  )
}

export function EmailTemplateEditor({ version, starter, fields, roles, onSaved, onClose, onDirtyChange }: {
  version?: TemplateVersion; starter?: ReturnType<typeof initialTemplate>; fields: MergeFields; roles: SchoolDefaults['roles'];
  onSaved: (version: TemplateVersion) => void; onClose: () => void; onDirtyChange?: (dirty: boolean) => void
}) {
  const heading = useId()
  const [entry, setEntry] = useState(() => version || !starter ? initialTemplate(version) : starter)
  const [pristine] = useState(entry)
  const [editedCopyFields, setEditedCopyFields] = useState(new Set<string>())
  const [validation, setValidation] = useState<{
    entry: typeof entry; feedback: Pick<TemplateVersion, 'validation_errors' | 'warnings'> | null
  }>({
    entry,
    feedback: { validation_errors: version?.validation_errors ?? [], warnings: version?.warnings ?? [] },
  })
  const [error, setError] = useState('')
  const [saving, setSaving] = useState(false)
  const [fallbacksOpen, setFallbacksOpen] = useState(false)
  const senderGaps = unfillableSenderFields(entry, roles)

  useEffect(() => {
    const cancellation = new AbortController()
    const timer = window.setTimeout(async () => {
      const result = await api.validateCohortEmailTemplate(entry, cancellation.signal).catch(() => null)
      if (!cancellation.signal.aborted) setValidation({ entry, feedback: result?.data ?? null })
    }, 400)

    return () => {
      window.clearTimeout(timer)
      cancellation.abort()
    }
  }, [entry, roles])

  useEffect(() => onDirtyChange?.(entry !== pristine), [entry, pristine, onDirtyChange])

  const patchRules = (patch: Partial<TemplateRules>) => setEntry(current => ({ ...current, rules: { ...current.rules, ...patch } }))

  function patchCopy(patch: Partial<Pick<typeof entry, 'name' | 'subject' | 'body'>>) {
    setEditedCopyFields(current => new Set([...current, ...Object.keys(patch)]))
    setEntry(current => ({ ...current, ...patch }))
  }

  const feedback = validation.entry === entry ? validation.feedback : null
  const visibleErrors = feedback?.validation_errors.filter(({ path, code }) => {
    if (code !== 'invalid_structure' || (path !== 'name' && path !== 'subject' && path !== 'body')) return true
    return entry[path] !== '' || editedCopyFields.has(path)
  }) ?? []

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setSaving(true)
    setError('')
    try {
      const result = await api.saveCohortEmailTemplate({ ...entry, template_key: version?.template_key, base_version: version?.version })
      if (result.data) onSaved(result.data)
      else setError(result.error || 'Could not save the template. Try again.')
    } finally {
      setSaving(false)
    }
  }

  return (
    <form onSubmit={event => void save(event)} aria-labelledby={heading} className="min-w-0 space-y-4 rounded-2xl border border-line p-4 sm:p-5">
      <h3 id={heading} className="text-base font-bold text-ink">
        {version ? `Edit template · Version ${version.version}` : 'New template'}
      </h3>
      <fieldset disabled={saving} className="min-w-0 space-y-4">
        <div className="grid gap-3 sm:grid-cols-2">
          <label className={`${LABEL} sm:col-span-2`}>
            <span>Template name</span>
            <input className={CONTROL} required maxLength={120} value={entry.name}
              onChange={event => patchCopy({ name: event.target.value })} />
          </label>
          <label className={LABEL}>
            <span>Sender role</span>
            <select className={CONTROL} value={entry.rules.signer_role_key}
              onChange={event => patchRules({ signer_role_key: event.target.value })}>
              {Object.entries(roles).map(([key, role]) => <option value={key} key={key}>{role.label}</option>)}
            </select>
          </label>
          <Category value={entry.rules.category} onChange={category => patchRules({ category })} />
        </div>
        <CopyFields copy={entry} fields={fields} onChange={patchCopy} />
        <IssueList issues={visibleErrors} />
        <IssueList issues={feedback?.warnings ?? []} warning />
        {senderGaps.length > 0 && (
          <div role="status" className="space-y-2 rounded-xl border border-warning-line bg-warning-soft p-3 text-sm text-warning-ink">
            <p className="font-semibold">The School sender has no title</p>
            <p className="break-words">
              This template uses {senderGaps.map(field => `{${field}}`).join(' and ')}, but the School role has no title, so it would be
              blank. Previews and sends of any message that uses it will be refused until you add a fallback, set a title for the School
              role in Sender roles and field aliases, or remove the field.
            </p>
            <Button size="sm" variant="secondary" onClick={() => {
              patchRules({ fields: { ...entry.rules.fields, ...Object.fromEntries(senderGaps.map(field => [field, entry.rules.fields[field] ?? ''])) } })
              setFallbacksOpen(true)
            }}>Add a fallback</Button>
          </div>
        )}
        {!validation.feedback && (
          <p role="status" className="text-sm text-warning-ink">Could not validate the current draft. Edit the draft to try again.</p>
        )}
        <EmailTemplateTiming rules={entry.rules} onChange={patchRules} />
        <AudienceFields rules={entry.rules} onChange={patchRules} />
        <Variants variants={entry.rules.variants} fields={fields} onChange={variants => patchRules({ variants })} />
        <FallbackFields values={entry.rules.fields} fields={fields} open={fallbacksOpen} onToggle={setFallbacksOpen}
          onChange={fields => patchRules({ fields })} />
        {error && <p role="alert" className="text-sm text-danger-ink">{error}</p>}
        <div className="flex flex-col gap-2 sm:flex-row">
          <Button type="submit">{saving ? 'Saving…' : version ? 'Save new version' : 'Save draft'}</Button>
          <Button variant="quiet" onClick={onClose}>Close editor</Button>
        </div>
      </fieldset>
    </form>
  )
}
