import { useEffect, useState } from 'react'
import { api } from '../../../lib/api'

export function CohortDictationSetting({ cohortId }: { cohortId: number }) {
  const [enabled, setEnabled] = useState<boolean | null>(null)
  const [saving, setSaving] = useState(false)
  const [message, setMessage] = useState('')

  useEffect(() => {
    let active = true
    void api.getFeatureSettings(cohortId).then(({ data }) => {
      if (active && data?.defaults.voice_dictation) setEnabled(data.features.voice_dictation === true)
    })
    return () => { active = false }
  }, [cohortId])

  async function save(next: boolean) {
    setSaving(true)
    setMessage('')
    try {
      const { data } = await api.saveFeatureSettings({ features: { voice_dictation: next } }, cohortId)
      if (!data) throw new Error('Save failed')
      setEnabled(data.features.voice_dictation === true)
      setMessage('Voice dictation setting saved.')
    } catch {
      setMessage('Could not save voice dictation. Try again.')
    } finally {
      setSaving(false)
    }
  }

  if (enabled === null) return null

  return (
    <label className="flex flex-col gap-2 rounded-2xl border border-line p-4">
      <span className="text-sm font-semibold text-ink">Voice dictation</span>
      <select
        className="min-h-11 rounded-xl border border-line bg-surface-raised px-3 text-ink"
        disabled={saving}
        value={enabled ? 'on' : 'off'}
        onChange={(event) => void save(event.target.value === 'on')}
      >
        <option value="on">On</option>
        <option value="off">Off</option>
      </select>
      <span className="text-sm text-ink-secondary">Allow learners to dictate drafts in this class.</span>
      <span role="status" className="text-sm text-ink-secondary">{message}</span>
    </label>
  )
}
