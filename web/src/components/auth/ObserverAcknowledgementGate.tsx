import { useState } from 'react'
import { ShieldCheck } from 'lucide-react'
import { api } from '../../lib/api'
import { useSchoolBrand } from '../../lib/schoolBrand'
import type { components } from '../../types/api.generated'
import { MaintenanceBanner } from '../shared/MaintenanceBanner'
import { Button } from '../ui/Button'
import { SchoolSwitchDialog } from './SchoolPicker'

type GateProps = {
  acknowledgement?: components['schemas']['ObserverAcknowledgement']
  accountEmail: string
  canSwitchSchools: boolean
  onSignOut: () => Promise<unknown>
  refresh: () => Promise<unknown>
}

export function ObserverAcknowledgementGate({ acknowledgement, accountEmail, canSwitchSchools, onSignOut, refresh }: GateProps) {
  const { schoolName } = useSchoolBrand()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [switchingSchool, setSwitchingSchool] = useState(false)

  async function run(action: () => Promise<unknown>, fallback: string) {
    if (busy) return
    setError('')
    setBusy(true)
    try {
      await action()
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : fallback)
    } finally {
      setBusy(false)
    }
  }

  async function agree() {
    if (acknowledgement) {
      const result = await api.acceptObserverAcknowledgement(acknowledgement.version)
      if (result.errorCode === 'observer_acknowledgement_version_mismatch') await refresh()
      if (!result.data?.observer_acknowledgement.accepted) {
        throw new Error(result.error || 'Could not save your acknowledgement. Try again.')
      }
    }
    await refresh()
  }

  return (
    <div className="flex min-h-svh flex-col bg-surface-page text-ink">
      <MaintenanceBanner />
      <main className="safe-px flex flex-1 items-center justify-center py-8">
        <section aria-labelledby="observer-acknowledgement-title" className="w-full max-w-lg space-y-5 rounded-2xl border border-line bg-surface-raised p-5 sm:p-8">
          <header className="space-y-2">
            <ShieldCheck className="size-7 text-primary-ink" aria-hidden="true" />
            <h1 id="observer-acknowledgement-title" className="text-2xl font-bold">Student records access</h1>
            <p className="text-sm text-ink-secondary [overflow-wrap:anywhere]">{schoolName} · {accountEmail}</p>
          </header>
          {acknowledgement ? (
            <ul className="list-disc space-y-2 pl-5 text-sm leading-6 text-ink-secondary">
              {acknowledgement.statements.map((statement) => <li key={statement}>{statement}</li>)}
            </ul>
          ) : <p role="status" className="text-sm text-ink-secondary">Could not load the acknowledgement. Try again to continue.</p>}
          {error && <p role="alert" className="rounded-xl bg-danger-soft p-3 text-sm text-danger-ink">{error}</p>}
          <div className="flex flex-wrap items-center gap-2">
            <Button size="lg" fullWidth disabled={busy} onClick={() => void run(agree, 'Could not load your access. Try again.')}>
              {busy ? 'Working…' : acknowledgement ? 'Agree and continue' : 'Try again'}
            </Button>
            {canSwitchSchools && <Button variant="quiet" disabled={busy} onClick={() => setSwitchingSchool(true)}>Switch school</Button>}
            <Button variant="quiet" disabled={busy} onClick={() => void run(onSignOut, 'Could not sign out. Try again.')}>Use a different account</Button>
          </div>
        </section>
        {switchingSchool && <SchoolSwitchDialog onClose={() => setSwitchingSchool(false)} />}
      </main>
    </div>
  )
}
