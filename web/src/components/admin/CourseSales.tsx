import { useState } from 'react'
import { api } from '../../lib/api'
import type { CourseOfferingTerms } from '../../types/api'
import { Button } from '../ui/Button'

type Sales = NonNullable<CourseOfferingTerms['course_sales']>
type Action = 'test' | 'open' | 'close' | 'remove'

export function CourseSales({ id, sales, enabled, ready, dirty, onChange }: {
  id: number
  sales: Sales
  enabled: boolean
  ready: boolean
  dirty: boolean
  onChange: (sales: Sales, enabled: boolean) => void
}) {
  const [email, setEmail] = useState('')
  const [action, setAction] = useState<Action | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const tester = sales.test_student_email
  const blocked = sales.blocked_reason
  const testEmail = email.trim() || (!enabled && tester) || ''
  const canStart = ready && !dirty && (!enabled || tester) && !blocked
  // The same test student can always pick up their test again; a purchase in progress only stops changes.
  const canResume = !canStart && ready && !dirty && !enabled && Boolean(tester)
  const stage = enabled && ready ? (tester ? 'Testing' : 'Open')
    : !enabled && sales.revision ? 'Closed' : ready && !dirty ? 'Ready to test' : 'Not ready'
  const labels = { test: tester ? (enabled ? 'Change student' : 'Resume test') : 'Start test', open: 'Open sales', close: 'Close sales', remove: 'Remove test student' }
  const explanations = {
    test: `Only ${testEmail} can check out. Everyone else with the link will see “Not open yet”.`,
    open: 'Anyone eligible with the course link can buy it. This ends any test restriction.',
    close: 'Students can’t start or resume checkout here. Existing buyers keep access. Payments already in progress may still complete.',
    remove: 'Sales will stay closed. You can select another student or open sales later.',
  }

  async function update(change: Action | null) {
    setBusy(true)
    setError('')
    try {
      const response = change ? await api.updateCohort(id, {
        public_checkout_enabled: change === 'test' || change === 'open',
        // Closing always goes through, even if another admin changed sales since this page loaded.
        ...(change === 'close' ? {} : { sales_revision: sales.revision, test_student_email: change === 'test' ? testEmail : null }),
      }) : await api.getCohort(id)
      const next = response.data?.cohort
      if (response.error || response.fromCache || !next?.course_sales) {
        setError(response.error || 'Could not check sales. Refresh sales and try again.')
        return
      }
      onChange(next.course_sales, Boolean(next.public_checkout_enabled))
      setEmail('')
    } catch {
      setError('Could not confirm the change. Refresh sales before trying again.')
    } finally {
      setBusy(false)
      setAction(null)
    }
  }

  return <section className="space-y-3 rounded-2xl border border-line bg-surface-raised p-4 text-sm [overflow-wrap:anywhere]" aria-label="Course sales">
    <h3 className="text-base font-bold" aria-live="polite">Sales · {stage}</h3>
    {tester && <p>Test student · {tester}</p>}
    {enabled && tester && <p>Only this student can check out. Everyone else sees “Not open yet”.</p>}
    {enabled && !ready && <p>The checkout switch is on. Check the saved settings before sharing the link.</p>}
    {!ready && <p>Complete the checkout checklist below before starting a test or opening sales.</p>}
    {dirty && <p>Save your offering changes before starting a test or opening sales.</p>}
    {blocked && <p className="text-ink-secondary">{blocked}</p>}
    {error && <p role="alert" className="text-danger-ink">{error}</p>}
    {action ? <div className="space-y-3">
      <p role="status">{explanations[action]}</p>
      <div className="flex flex-wrap gap-2">
        <Button disabled={busy || (action === 'open' && !canStart) || (action === 'test' && !canStart && !canResume)} onClick={() => void update(action)}>{busy ? 'Saving…' : `Confirm: ${labels[action]}`}</Button>
        <Button disabled={busy} variant="secondary" onClick={() => setAction(null)}>Cancel</Button>
      </div>
    </div> : <>
      {canStart && <>
        <label className="block font-semibold">{tester ? 'New student email (optional)' : 'Test student email'}
          <input className="app-control mt-1 min-h-11 w-full text-base" type="email" autoComplete="off" onKeyDown={event => { if (event.key === 'Enter') event.preventDefault() }} value={email} onChange={event => setEmail(event.target.value)} />
        </label>
        <p className="text-ink-secondary">Use the exact email of an active student at this school.</p>
      </>}
      <div className="flex flex-wrap gap-2">
        {canStart && <>
          <Button variant="secondary" disabled={!testEmail || busy} onClick={() => setAction('test')}>{labels.test}</Button>
          <Button disabled={busy || Boolean(email.trim())} onClick={() => setAction('open')}>Open sales</Button>
        </>}
        {canResume && <Button variant="secondary" disabled={busy} onClick={() => setAction('test')}>{labels.test}</Button>}
        {/* Shown even when this page thinks sales are closed: another admin may have opened them. */}
        <Button variant="danger" disabled={busy} onClick={() => setAction('close')}>Close sales</Button>
        {!enabled && tester && !blocked && <Button variant="secondary" disabled={busy} onClick={() => setAction('remove')}>Remove test student</Button>}
        {(blocked || error) && <Button variant="secondary" disabled={busy} onClick={() => void update(null)}>{busy ? 'Checking…' : 'Refresh sales'}</Button>}
      </div>
    </>}
  </section>
}
