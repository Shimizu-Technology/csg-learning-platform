import { useEffect, useId, useState, type FormEvent, type ReactNode } from 'react'
import { Mail } from 'lucide-react'
import { useAuthContext } from '../../../contexts/AuthContext'
import { useConfirm } from '../../../contexts/ConfirmContext'
import { useToast } from '../../../contexts/ToastContext'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { Badge } from '../../ui/Badge'
import { Button } from '../../ui/Button'

type Settings = components['schemas']['CohortEmailSettings']
type Update = components['schemas']['CohortEmailSettingsUpdate']

export function SchoolEmailSettingsPanel({ children }: { children?: ReactNode }) {
  const { user, schoolFeatures } = useAuthContext()
  if (!(user?.is_platform_owner || schoolFeatures?.cohort_emails)) return null

  return <SchoolEmailSettingsForm>{children}</SchoolEmailSettingsForm>
}

function SchoolEmailSettingsForm({ children }: { children?: ReactNode }) {
  const headingId = useId()
  const inputId = useId()
  const toast = useToast()
  const confirm = useConfirm()
  const [settings, setSettings] = useState<Settings | null>(null)
  const [address, setAddress] = useState('')
  const [loadingError, setLoadingError] = useState('')
  const [saveError, setSaveError] = useState('')
  const [attempt, setAttempt] = useState(0)
  const [saving, setSaving] = useState(false)

  useEffect(() => {
    let active = true
    async function load() {
      const result = await api.getCohortEmailSettings()
      if (!active) return
      if (result.data) setSettings(result.data)
      else setLoadingError(result.error || 'Could not load cohort email settings.')
    }
    void load()
    return () => { active = false }
  }, [attempt])

  async function save(update: Update, message: string) {
    setSaving(true)
    setSaveError('')
    try {
      const result = await api.saveCohortEmailSettings(update)
      if (result.data) {
        setSettings(result.data)
        if (update.cohort_email_reply_to) setAddress('')
        toast.success(message)
      } else {
        setSaveError(result.error || 'Could not save cohort email settings. Try again.')
      }
    } finally {
      setSaving(false)
    }
  }

  // Turning off stops scheduled and queued sends and hides this panel from school admins,
  // so say what happens before doing it.
  async function turnOff(canEnable: boolean) {
    const confirmed = await confirm({
      title: 'Turn off cohort email?',
      description: 'Cohort emails stop right away for every cohort in this school, including emails that are scheduled or queued. '
        + 'A message already being handed to the email service may still go out. Emails already sent stay in each cohort’s history.',
      note: (canEnable
        ? 'School admins won’t see this panel or the email template library until you turn cohort email back on.'
        : 'This panel and the email template library will be hidden for school admins. Only the platform owner can turn cohort email back on.')
        + ' When it’s back on, each cohort’s email schedule needs to be approved again before anything sends.',
      confirmLabel: 'Turn off cohort email', cancelLabel: 'Keep it on', tone: 'danger',
    })
    if (confirmed) await save({ enabled: false }, 'Cohort email turned off.')
  }

  function confirmAddress(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    void save({ cohort_email_reply_to: address.trim() }, 'Reply-To confirmed.')
  }

  if (settings && !settings.can_enable && !settings.enabled) return null

  const panel = (
    <section className="app-surface space-y-4 p-5 sm:p-6" aria-labelledby={headingId}>
      <div className="flex flex-wrap items-center gap-2">
        <Mail className="size-4 text-ink-muted" aria-hidden="true" />
        <h2 id={headingId} className="text-lg font-bold tracking-tight text-ink">Cohort email</h2>
        {settings && <Badge tone={settings.enabled ? 'success' : 'neutral'}>{settings.enabled ? 'On' : 'Off'}</Badge>}
      </div>
      {loadingError ? (
        <div className="flex flex-wrap items-center gap-3">
          <p role="alert" className="text-sm text-danger-ink">{loadingError}</p>
          <Button variant="secondary" onClick={() => {
            setLoadingError('')
            setAttempt(attempt + 1)
          }}>Try again</Button>
        </div>
      ) : !settings ? (
        <p role="status" className="text-sm text-ink-muted">Loading cohort email settings…</p>
      ) : (
        <>
          {settings.can_enable && (
            <form onSubmit={confirmAddress} className="max-w-lg space-y-3">
              <div>
                <label htmlFor={inputId} className="block text-sm font-semibold text-ink">Reply-To address</label>
                <p id={`${inputId}-help`} className="mt-1 text-sm text-ink-secondary">
                  {settings.reply_to_configured ? 'Confirmed. Enter an address to replace it.' : 'Confirm where replies to cohort emails should go.'}
                </p>
              </div>
              <input id={inputId} type="email" className="app-control min-h-11 w-full" required maxLength={254}
                disabled={saving} aria-describedby={`${inputId}-help`} value={address} onChange={(event) => setAddress(event.target.value)} />
              <div className="flex flex-col gap-2 sm:flex-row">
                {settings.suggested_support_email && !settings.reply_to_configured && (
                  <Button variant="secondary" disabled={saving} onClick={() => setAddress(settings.suggested_support_email ?? '')}>
                    Use school support address
                  </Button>
                )}
                <Button type="submit" variant="secondary" disabled={saving || !address.trim()}>Confirm Reply-To</Button>
              </div>
            </form>
          )}
          {settings.can_enable && !settings.sender_ready && (
            <p className="text-sm text-ink-secondary">A verified school sender is required to turn on cohort email.</p>
          )}
          {saveError && <p role="alert" className="text-sm text-danger-ink">{saveError}</p>}
          {settings.enabled ? (
            <Button variant="danger" className="w-full sm:w-auto" disabled={saving}
              onClick={() => void turnOff(settings.can_enable)}>
              Turn off cohort email
            </Button>
          ) : (
            <Button className="w-full sm:w-auto" disabled={saving || !settings.sender_ready || !settings.reply_to_configured}
              onClick={() => void save({ enabled: true }, 'Cohort email turned on.')}>
              Turn on cohort email
            </Button>
          )}
        </>
      )}
    </section>
  )

  return <>{panel}{settings?.enabled && children}</>
}
