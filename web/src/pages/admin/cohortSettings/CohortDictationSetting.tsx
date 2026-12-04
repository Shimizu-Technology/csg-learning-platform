import { useEffect, useState } from 'react'
import { api } from '../../../lib/api'

export function CohortDictationSetting({ cohortId }: { cohortId: number }) {
  const [enabled, setEnabled] = useState<boolean | 'loading' | 'error' | 'school-disabled'>('loading')
  const [loadAttempt, setLoadAttempt] = useState(0)
  const [saving, setSaving] = useState(false)
  const [message, setMessage] = useState('')

  useEffect(() => {
    let active = true
    setEnabled('loading')
    void api.getFeatureSettings(cohortId).then(({ data }) => {
      if (!active) return
      if (!data) setEnabled('error')
      else if (!data.defaults.voice_dictation) setEnabled('school-disabled')
      else setEnabled(data.features.voice_dictation === true)
    }).catch(() => {
      if (active) setEnabled('error')
    })
    return () => { active = false }
  }, [cohortId, loadAttempt])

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

  if (enabled === 'school-disabled') return null
  if (enabled === 'loading') return <p role="status">Loading voice dictation setting…</p>
  if (enabled === 'error') {
    return (
      <div className="flex flex-col items-start gap-2 rounded-2xl border border-line p-4">
        <p role="alert" className="text-sm text-ink">Could not load voice dictation.</p>
        <button
          type="button"
          className="min-h-11 rounded-xl border border-line px-3 text-sm font-semibold text-ink"
          onClick={() => setLoadAttempt((attempt) => attempt + 1)}
        >
          Retry
        </button>
      </div>
    )
  }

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
