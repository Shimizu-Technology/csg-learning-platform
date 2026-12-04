import { useState, type FormEvent } from 'react'
import { api } from '../../../lib/api'
import { Button } from '../../ui/Button'
import { CONTROL, LABEL, type DefaultsInput, type SchoolDefaults } from './templateAuthoring'

const ROLE_ALIASES = {
  instructor_name: 'Instructor name',
  program_lead_name: 'Program lead name',
  program_lead_title: 'Program lead title',
  lead_instructor_name: 'Lead instructor name',
}
const PHASE_ALIASES = { live_start_date: 'Live class start date', live_class_link: 'Live class link' }

function RoleForm({ selected, role, saving, onSave }: {
  selected: string; role?: SchoolDefaults['roles'][string]; saving: boolean;
  onSave: (changes: DefaultsInput) => Promise<boolean>
}) {
  const [label, setLabel] = useState(role?.label ?? '')
  const [title, setTitle] = useState(role?.title ?? '')

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const key = selected || `role-${crypto.randomUUID()}`
    const saved = await onSave({ roles: { [key]: { label: label.trim(), title: title.trim() || undefined } } })
    if (saved && !selected) {
      setLabel('')
      setTitle('')
    }
  }

  return (
    <form onSubmit={event => void submit(event)} className="grid gap-2 sm:grid-cols-2">
      <label className={LABEL}>
        <span>Role label</span>
        <input className={CONTROL} required maxLength={120} value={label} onChange={event => setLabel(event.target.value)} />
      </label>
      <label className={LABEL}>
        <span>Default title (optional)</span>
        <input className={CONTROL} maxLength={120} value={title} onChange={event => setTitle(event.target.value)} />
      </label>
      <div>
        <Button type="submit" variant="secondary" size="sm" disabled={saving || !label.trim()}>
          {selected ? 'Save role' : 'Add role'}
        </Button>
      </div>
    </form>
  )
}

function AliasForm({ aliasKey, defaults, saving, onSave }: {
  aliasKey: string; defaults: SchoolDefaults; saving: boolean;
  onSave: (changes: DefaultsInput) => Promise<boolean>
}) {
  const [target, setTarget] = useState(defaults.field_alias_bindings[aliasKey] ?? '')
  const phaseAlias = Object.hasOwn(PHASE_ALIASES, aliasKey)

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    void onSave({ field_alias_bindings: { [aliasKey]: target.trim() || null } })
  }

  return (
    <form onSubmit={submit} className="space-y-2">
      {phaseAlias ? (
        <label className={LABEL}>
          <span>Phase key (optional)</span>
          <input className={CONTROL} value={target} maxLength={80} onChange={event => setTarget(event.target.value)} />
        </label>
      ) : (
        <label className={LABEL}>
          <span>Use sender role</span>
          <select className={CONTROL} value={target} onChange={event => setTarget(event.target.value)}>
            <option value="">Use default binding</option>
            {Object.entries(defaults.roles).map(([key, role]) => <option value={key} key={key}>{role.label}</option>)}
          </select>
        </label>
      )}
      <Button type="submit" variant="secondary" size="sm" disabled={saving}>Save field alias</Button>
    </form>
  )
}

export function SchoolEmailAuthoringDefaults({ defaults, onSaved }: { defaults: SchoolDefaults; onSaved: () => void }) {
  const [selected, setSelected] = useState('')
  const [aliasKey, setAliasKey] = useState('instructor_name')
  const [status, setStatus] = useState('')
  const [error, setError] = useState('')
  const [saving, setSaving] = useState(false)

  async function save(changes: DefaultsInput) {
    setSaving(true)
    setStatus('')
    setError('')
    try {
      const result = await api.saveCohortEmailSettings({ defaults: changes })
      if (result.data) {
        setStatus('School email defaults saved.')
        onSaved()
        return true
      }
      setError(result.error || 'Could not save school email defaults. Try again.')
      return false
    } finally {
      setSaving(false)
    }
  }

  return (
    <details className="rounded-2xl border border-line px-4">
      <summary className="min-h-11 cursor-pointer py-3 text-sm font-semibold text-ink">Sender roles and field aliases</summary>
      <div className="grid gap-4 pb-4 md:grid-cols-2">
        <div className="space-y-2">
          <label className={LABEL}>
            <span>Sender role to edit</span>
            <select className={CONTROL} value={selected} onChange={event => setSelected(event.target.value)}>
              <option value="">New custom role</option>
              {Object.entries(defaults.roles).map(([key, role]) => <option value={key} key={key}>{role.label}</option>)}
            </select>
          </label>
          <RoleForm key={selected} selected={selected} role={defaults.roles[selected]} saving={saving} onSave={save} />
        </div>
        <div className="space-y-2">
          <label className={LABEL}>
            <span>Field alias to edit</span>
            <select className={CONTROL} value={aliasKey} onChange={event => setAliasKey(event.target.value)}>
              {Object.entries({ ...ROLE_ALIASES, ...PHASE_ALIASES }).map(([key, label]) => <option value={key} key={key}>{label}</option>)}
            </select>
          </label>
          <AliasForm key={`${aliasKey}:${defaults.field_alias_bindings[aliasKey] ?? ''}`}
            aliasKey={aliasKey} defaults={defaults} saving={saving} onSave={save} />
        </div>
      </div>
      {status && <p role="status" className="pb-3 text-sm text-success-ink">{status}</p>}
      {error && <p role="alert" className="pb-3 text-sm text-danger-ink">{error}</p>}
    </details>
  )
}
