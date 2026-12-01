import { useId, useMemo, useState } from 'react'
import { useAuthContext } from '../../contexts/AuthContext'
import { matchingTimeZones, preservesLegacyViewerTime, resolveViewerZone, showsTimeZoneSettings, timeZoneName, timeZoneOptionsLabel } from '../../lib/schoolTime'
import { Button } from '../ui/Button'

export function TimeZoneSettings() {
  const { user, deviceZone, updateTimeZone, schoolSlug } = useAuthContext()
  const [open, setOpen] = useState(false)
  const [search, setSearch] = useState('')
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  const [dismissed, setDismissed] = useState<string | null>(null)
  const searchId = useId()
  const zones = useMemo(() => open ? matchingTimeZones(search) : [], [open, search])
  if (!user || !updateTimeZone || !showsTimeZoneSettings(Boolean(schoolSlug), user.time_zone, deviceZone)) return null

  const manual = user.time_zone_source === 'manual'
  const zone = resolveViewerZone(user)
  const hintKey = `csg.time-zone.hint.${user.id}.${zone}.${deviceZone}`
  let seen = dismissed === hintKey
  try { seen ||= localStorage.getItem(hintKey) === 'seen' } catch { /* Storage is optional. */ }
  const hint = manual && deviceZone && !preservesLegacyViewerTime(zone, deviceZone) && !seen
  const acknowledge = () => {
    if (!hint) return
    setDismissed(hintKey)
    try { localStorage.setItem(hintKey, 'seen') } catch { /* The hint stays dismissed in this view. */ }
  }

  async function save(next: string | null, source: 'auto' | 'manual') {
    setSaving(true)
    setError('')
    try {
      await updateTimeZone?.(next, source)
      setOpen(false)
      setSearch('')
    } catch {
      setError('Could not save your time zone. Try again.')
    } finally {
      setSaving(false)
    }
  }

  return <section aria-label="Time zone" className="app-surface space-y-3 p-4 sm:p-6">
    <div className="flex flex-wrap items-center justify-between gap-2">
      <div>
        <h2 className="font-semibold text-ink">Time zone</h2>
        <p className="text-sm text-ink-secondary">{manual ? timeZoneName(zone) : `Automatic (${timeZoneName(zone)})`}</p>
        {!manual && deviceZone && !preservesLegacyViewerTime(zone, deviceZone) && <p className="text-sm text-ink-secondary">Detected device zone · {timeZoneName(deviceZone)}</p>}
      </div>
      <Button aria-expanded={open} variant="secondary" disabled={saving} onClick={() => { acknowledge(); setOpen(!open) }}>{open ? 'Close' : 'Change'}</Button>
    </div>
    {hint && <div className="flex flex-wrap items-center gap-2 text-sm text-ink-secondary">
      <p>Your device is on {timeZoneName(deviceZone)}. Times are shown in {timeZoneName(zone)}.</p>
      <Button variant="secondary" onClick={acknowledge}>Dismiss</Button>
    </div>}
    {open && <div className="space-y-3">
      <Button variant="secondary" disabled={saving} onClick={() => void save(deviceZone ?? null, 'auto')}>Use automatic</Button>
      <div>
        <label htmlFor={searchId} className="text-sm font-medium text-ink">Search time zones</label>
        <input id={searchId} type="search" value={search} onChange={(event) => setSearch(event.target.value)} className="mt-1 min-h-11 w-full rounded-xl border border-line bg-surface-raised px-3 text-ink" />
      </div>
      <ul className="max-h-64 overflow-y-auto rounded-xl border border-line">
        {zones.map((option) => <li key={option}>
          <button type="button" disabled={saving} aria-pressed={manual && option === zone} className="min-h-11 w-full px-3 text-left text-sm text-ink hover:bg-surface-page aria-pressed:font-bold" onClick={() => void save(option, 'manual')}>
            {timeZoneOptionsLabel(option)}
          </button>
        </li>)}
      </ul>
      {zones.length === 0 && <p role="status" className="text-sm text-ink-secondary">No matching time zones.</p>}
      {error && <p role="alert" className="text-sm text-ink">{error}</p>}
    </div>}
  </section>
}
