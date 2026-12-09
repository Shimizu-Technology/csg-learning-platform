import { useState } from 'react'
import { ArrowDown, ArrowUp, Plus, Trash2 } from 'lucide-react'
import { Button } from '../../ui/Button'
import { configControl, configLabel, configSection, type EmailConfiguration } from './configurationFields'

type Sequence = EmailConfiguration['sequence_overrides']
type Entry = Sequence['entries'][number]
type Template = EmailConfiguration['templates'][number]

// Short enough that a phone's native select keeps the version in view. The full details show below it.
function templateLabel(template: Template) {
  return `v${template.version} · ${template.name}${template.cohort_id ? ' (cohort)' : ''}`
}

export function CohortEmailSequenceEditor({
  draft, onChange,
}: {
  draft: EmailConfiguration
  onChange: (fields: Partial<EmailConfiguration>) => void
}) {
  const sequence = draft.sequence_overrides
  const [toAdd, setToAdd] = useState('')
  const active = draft.templates.filter((template) => template.selectable)
  const unused = active.filter((template) => !sequence.entries.some((entry) => entry.key === template.template_key))
  const variants = { not_started: 'Hasn’t started', started: 'Already started' }
  const change = (fields: Partial<Sequence>) => onChange({ sequence_overrides: { ...sequence, ...fields } })

  function pick(versionId: string, existing?: Entry) {
    const template = active.find((option) => option.id === Number(versionId))
    if (!template) return
    const entry = {
      key: existing?.key || template.template_key, template_key: template.template_key,
      template_version_id: template.id, variant_overrides: {},
    }
    if (existing) {
      change({ entries: sequence.entries.map((item) => item.key === existing.key ? entry : item) })
      return
    }
    change({ entries: [...sequence.entries, entry], omitted_keys: sequence.omitted_keys.filter((key) => key !== entry.key) })
    setToAdd('')
  }

  function remove(entry: Entry) {
    change({
      entries: sequence.entries.filter((item) => item.key !== entry.key),
      omitted_keys: sequence.mode === 'inherit' ? [...sequence.omitted_keys, entry.key] : sequence.omitted_keys,
    })
  }

  function move(index: number, direction: -1 | 1) {
    const entries = [...sequence.entries]
    const [entry] = entries.splice(index, 1)
    entries.splice(index + direction, 0, entry)
    change({ entries })
  }

  return (
    <section className={configSection} aria-labelledby="email-sequence-heading">
      <h3 id="email-sequence-heading" className="font-bold text-ink">Email sequence</h3>
      <label className={configLabel}>
        <span>Starting point</span>
        <select className={configControl} value={sequence.mode} onChange={(event) => {
          change({ mode: event.target.value as Sequence['mode'] })
        }}>
          <option value="inherit">Use applicable defaults</option>
          <option value="custom">Use only selected emails</option>
        </select>
      </label>
      {sequence.entries.length === 0 && <p className="text-sm text-ink-muted">No emails selected for this cohort.</p>}
      {sequence.entries.length > 0 && (
        <ol className="space-y-3">
          {sequence.entries.map((entry, index) => {
            const selected = draft.templates.find((option) => option.id === entry.template_version_id)
            const choices = selected && !selected.selectable ? [selected, ...active] : active
            return (
              <li key={entry.key} className="min-w-0 space-y-2 rounded-xl border border-line p-3">
                <div className="grid min-w-0 gap-2 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-end">
                  <label className={configLabel}>
                    <span>Email {index + 1}</span>
                    <select className={configControl} value={selected?.id ?? ''} onChange={(event) => pick(event.target.value, entry)}>
                      {!selected && <option value="" disabled>Choose a template</option>}
                      {choices.map((option) => <option value={option.id} key={option.id}>{templateLabel(option)}</option>)}
                    </select>
                  </label>
                  <div className="flex gap-1">
                    <Button variant="quiet" className="w-11 px-0" aria-label={`Move email ${index + 1} up`} onClick={() => move(index, -1)} disabled={index === 0}>
                      <ArrowUp className="size-4" aria-hidden="true" />
                    </Button>
                    <Button variant="quiet" className="w-11 px-0" aria-label={`Move email ${index + 1} down`} onClick={() => move(index, 1)} disabled={index === sequence.entries.length - 1}>
                      <ArrowDown className="size-4" aria-hidden="true" />
                    </Button>
                    <Button variant="quiet" className="w-11 px-0" aria-label={`Omit email ${index + 1}`} onClick={() => remove(entry)}>
                      <Trash2 className="size-4" aria-hidden="true" />
                    </Button>
                  </div>
                </div>
                {selected && (
                  <p className="break-words text-sm text-ink-muted">
                    {selected.name} · Version {selected.version}{selected.cohort_id ? ' · Cohort version' : ''}
                    {' · '}{selected.recipient_local_send_window ? 'Recipient’s local time' : 'School time'}
                  </p>
                )}
                {selected?.variants.map((variant) => (
                  <label key={variant.key} className="flex min-h-11 items-center gap-2 text-sm text-ink">
                    <input type="checkbox" checked={entry.variant_overrides[variant.key] ?? variant.enabled} onChange={(event) => {
                      const variant_overrides = { ...entry.variant_overrides, [variant.key]: event.target.checked }
                      change({ entries: sequence.entries.map((item) => item.key === entry.key ? { ...item, variant_overrides } : item) })
                    }} />
                    Include the {variants[variant.progress_filter].toLowerCase()} variant
                  </label>
                ))}
              </li>
            )
          })}
        </ol>
      )}
      <div className="grid min-w-0 items-end gap-2 sm:grid-cols-[minmax(0,1fr)_auto]">
        <label className={configLabel}>
          <span>Template to add</span>
          <select className={configControl} value={toAdd} onChange={(event) => setToAdd(event.target.value)}>
            <option value="">{active.length ? 'Choose a template' : 'No templates available'}</option>
            {unused.map((option) => <option value={option.id} key={option.id}>{templateLabel(option)}</option>)}
          </select>
        </label>
        <Button variant="secondary" disabled={!toAdd} onClick={() => pick(toAdd)}><Plus className="size-4" aria-hidden="true" />Add email</Button>
      </div>
    </section>
  )
}
