import { useCallback, useRef, useState } from 'react'
import { BookOpen, ExternalLink, Layers3, Receipt, Settings, ShoppingCart, Users } from 'lucide-react'
import { ReturnOrigin } from '../../../contexts/PreviewNavigationContext'
import { RecordHeader } from '../../../components/shared/RecordHeader'
import { RelatedPanel, scrollToSection } from '../../../components/shared/RelatedPanel'
import { RecordLink } from '../../../components/shared/RecordLink'
import { Badge, type BadgeTone } from '../../../components/ui/Badge'
import { Button, LinkButton } from '../../../components/ui/Button'
import { api } from '../../../lib/api'
import { useBackLink } from '../../../lib/recordOrigin'
import { useRecordDetail } from '../../../lib/recordDetail'
import { cohortPath, curriculumPath } from '../../../lib/routes'
import { plural } from '../../../lib/recordUsage'
import { formatShortDateTime } from '../../../lib/format'
import { humanize } from '../../../lib/glossary'
import type { RelatedRow } from '../../../lib/recordRelated'
import type { OfferingDetail } from '../../../types/api'
import { DetailGate, EmptyRow, Facts, RecordLayout, Section, useRouteId } from './RecordParts'

type Purchase = OfferingDetail['purchases'][number]
type Resolution = NonNullable<Awaited<ReturnType<typeof api.resolvePayment>>['data']>

const paymentNotices = ['Access moved', 'Staff decide about access', 'Dispute opened', 'Dispute lost', 'Access granted; review enrollment']

function PaymentAlert({ alert, onChecked }: {
  alert: NonNullable<Purchase['alerts']>[number]
  onChecked: (result: Resolution) => void
}) {
  const checking = useRef(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [check, setCheck] = useState<Awaited<ReturnType<typeof api.checkPayment>>['data']>()
  const [note, setNote] = useState('')
  const [resolved, setResolved] = useState(false)

  async function review(save: boolean) {
    if (checking.current) return
    checking.current = true
    if (!save) setCheck(undefined)
    setBusy(true)
    setError('')
    try {
      if (save && check?.can_resolve) {
        const result = await api.resolvePayment(alert.id, check.revision, note.trim())
        if (!result.data?.resolved) throw new Error(result.error || 'Check Stripe again before saving.')
        setResolved(true)
        onChecked(result.data)
      } else {
        const result = await api.checkPayment(alert.id)
        if (!result.data) throw new Error(result.error || 'Couldn’t check Stripe. Try again.')
        setCheck(result.data)
      }
    } catch (reason) {
      setCheck(undefined)
      setError(reason instanceof Error ? reason.message : 'Couldn’t reach Stripe. Try again.')
    } finally {
      checking.current = false
      setBusy(false)
    }
  }

  if (resolved || alert.resolved_at) return <p className="text-ink-secondary">
    {resolved || alert.resolved_by_id ? <>Marked as checked · {alert.resolution_note || note}</>
      : paymentNotices.includes(alert.resolution_note ?? '') ? alert.message
        : [alert.intent_id, alert.resolution_note].filter(Boolean).join(' · ')}
  </p>

  return <div className="space-y-3 rounded-xl border border-line bg-surface p-4">
    <p className="font-semibold text-danger-ink">{alert.message}</p>
    {alert.reviewable && <Button variant="secondary" disabled={busy} onClick={() => void review(false)}>Check with Stripe</Button>}
    <div aria-live="polite">
      {busy && <p>Checking payments…</p>}
      {error && <p role="alert" className="text-danger-ink">{error}</p>}
      {check?.findings.map((finding) => <p key={finding}>{finding}</p>)}
    </div>
    {check?.can_resolve && <>
      <label className="block font-semibold">What did you check?
        <textarea className="mt-2 block w-full rounded-xl border border-line bg-surface-raised p-3 font-normal" required value={note} onChange={e => setNote(e.target.value)} />
      </label>
      <p>This saves what Stripe confirmed. It won’t move money or change course access.</p>
      <Button disabled={busy || !note.trim()} onClick={() => void review(true)}>Mark as checked</Button>
    </>}
  </div>
}

const STATUS: Record<string, { label: string; tone: BadgeTone }> = {
  paid: { label: 'Paid', tone: 'success' },
  pending: { label: 'Checkout started', tone: 'pending' },
  processing: { label: 'Confirming payment', tone: 'pending' },
  needs_help: { label: 'Check payment', tone: 'danger' },
  needs_attention: { label: 'Paid, no access', tone: 'danger' },
  starting: { label: 'Starting checkout', tone: 'pending' },
  setup_failed: { label: 'Checkout didn’t start', tone: 'danger' },
  refunded: { label: 'Refunded', tone: 'neutral' },
  disputed: { label: 'Disputed', tone: 'danger' },
  failed: { label: 'Failed', tone: 'danger' },
  expired: { label: 'Expired', tone: 'neutral' },
}
/** How the status counts read in the overview: "27 paid · 3 not finished". */
const COUNT_WORDS: Record<string, string> = { paid: 'paid', pending: 'not finished', refunded: 'refunded', disputed: 'disputed', failed: 'failed', expired: 'expired' }
const money = (cents: number | null | undefined) => (cents == null ? '—' : `$${(cents / 100).toFixed(2)}`)

/** A self-paced course's offering and purchases (L-3.2, admins): each purchase, its buyer and the enrollment it gave them. */
export function OfferingRecord() {
  const state = useRecordDetail('offering', useRouteId())
  return <DetailGate state={state} label="offering" icon={ShoppingCart} fallback={{ returnTo: '/admin/cohorts', returnLabel: 'Cohorts' }}>{(detail) => <OfferingPage key={detail.id} detail={detail} />}</DetailGate>
}

/**
 * The first page of purchases comes with the record; "Show more" continues
 * before the last one shown. The order (newest first by id) never changes, so
 * a checkout that changes status between pages is listed once.
 */
function useMorePurchases(detail: OfferingDetail) {
  const [rows, setRows] = useState<Purchase[]>(detail.purchases)
  const [next, setNext] = useState<number | null>(detail.purchases_next_before)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const loadMore = useCallback(async () => {
    if (!next || loading) return
    setLoading(true)
    setError(null)
    const result = await api.getRecordDetail('offering', detail.id, { purchasesBefore: next })
    const page = result.data?.detail
    if (page && page.type === 'offering' && page.id === detail.id) {
      setRows((current) => {
        const seen = new Set(current.map((row) => row.id))
        return [...current, ...page.purchases.filter((row) => !seen.has(row.id))]
      })
      setNext(page.purchases_next_before)
    } else {
      setError(result.error || "Couldn't load more. Try again.")
    }
    setLoading(false)
  }, [detail.id, next, loading])
  function updateStatus(id: number, alertId: number, result: Resolution) {
    const refunds = Object.entries(result.refunded_attempts ?? {})
    const failed = new Set(result.failed_attempts ?? [])
    setRows(current => current.map(row => row.id !== id ? row : {
      ...row,
      checkout_state: result.checkout_state,
      alerts: row.alerts?.map(alert => alert.id === alertId ? { ...alert, resolved_at: result.resolved_at ?? null } : alert),
      attempts: row.attempts?.map(attempt => {
        const refund = refunds.find(([, reference]) => reference === attempt.reference)
        if (refund) return { ...attempt, outcome: 'refunded', intent_id: refund[0] }
        return failed.has(attempt.reference) ? { ...attempt, outcome: 'failed' } : attempt
      }),
    }))
  }
  return { rows, next, loading, error, loadMore, updateStatus }
}

function OfferingPage({ detail }: { detail: OfferingDetail }) {
  const { cohort } = detail
  const back = useBackLink({ returnTo: cohortPath(cohort.id, 'settings'), returnLabel: `${cohort.name} · Settings` })
  const purchases = useMorePurchases(detail)
  const label = `Purchases · ${detail.title}`
  const counts = detail.status_counts
  const rows: RelatedRow[] = [
    { key: 'cohort', icon: Layers3, label: 'Cohort', value: cohort.name, to: cohortPath(cohort.id) },
    ...(detail.curriculum ? [{ key: 'curriculum', icon: BookOpen, label: 'Curriculum', value: detail.curriculum.name, to: curriculumPath(detail.curriculum.id) }] : []),
    { key: 'purchases', icon: Receipt, label: 'Purchases', count: detail.purchases_count, onSelect: () => scrollToSection('purchases') },
    { key: 'students', icon: Users, label: 'Enrolled', count: detail.enrolled_count, to: cohortPath(cohort.id, 'students') },
    { key: 'settings', icon: Settings, label: 'Offering settings', to: cohortPath(cohort.id, 'settings') },
  ]

  return <ReturnOrigin label={label}><div className="app-page-wide space-y-6">
    <RecordHeader
      back={back}
      breadcrumb={[{ label: cohort.name, to: cohortPath(cohort.id) }, { label: 'Settings', to: cohortPath(cohort.id, 'settings') }, { label: 'Purchases' }]}
      type={<span>{cohort.course_delivery === 'guided' ? 'Small-class course' : 'Self-paced course'} · Purchases</span>}
      title={detail.title}
      titleText={detail.title}
      status={detail.checkout_enabled ? <Badge tone="success">Checkout on</Badge> : <Badge>Checkout off</Badge>}
      context={<>
        <RecordLink record={{ type: 'cohort', id: cohort.id }} variant="plain" touchTarget>{cohort.name}</RecordLink>
        <span aria-hidden="true">·</span>
        <span className="tabular-nums">{money(detail.price_cents)}</span>
        <span aria-hidden="true">·</span>
        <span className="tabular-nums">{plural(counts.paid, 'paid purchase')}</span>
      </>}
      actions={detail.public_slug ? <LinkButton to={`/courses/${detail.public_slug}`} variant="secondary" size="sm"><ExternalLink className="h-4 w-4" aria-hidden="true" />Course page</LinkButton> : null}
    />

    <RecordLayout related={<RelatedPanel rows={rows} returnLabel={label} />}>
      <Section id="overview" title="Offering">
        <Facts items={[
          { label: 'Price', value: <span className="tabular-nums">{money(detail.price_cents)}</span> },
          { label: 'Paid so far', value: <span className="tabular-nums">{money(detail.paid_cents)} from {plural(counts.paid, 'purchase')}</span> },
          { label: 'Access', value: [detail.access_months != null ? `${plural(detail.access_months, 'month')} of lessons` : null, detail.support_weeks != null ? `${plural(detail.support_weeks, 'week')} of support` : null].filter(Boolean).join(', ') || 'Cohort schedule / fixed dates' },
          ...(detail.seat_limit != null ? [{ label: 'Seats', value: <span className="tabular-nums">{detail.seats_taken} of {detail.seat_limit}{detail.sold_out ? ' · Full' : ''}</span> }] : []),
          { label: 'Support instructor', value: detail.support_instructor ? <RecordLink record={{ type: 'staff', id: detail.support_instructor.id }} variant="plain">{detail.support_instructor.name}</RecordLink> : 'None' },
          { label: 'Checkouts', value: <span className="tabular-nums">{Object.entries(counts).filter(([, count]) => count > 0).map(([status, count]) => `${count} ${COUNT_WORDS[status] || humanize(status).toLowerCase()}`).join(' · ') || 'None yet'}</span> },
        ]} />
      </Section>

      <Section id="purchases" title="Purchases" count={detail.purchases_count > purchases.rows.length ? `Showing ${purchases.rows.length} of ${detail.purchases_count}` : String(detail.purchases_count)}>
        {purchases.rows.length ? <ul className="divide-y divide-line">
          {purchases.rows.map((purchase) => {
            const status = STATUS[purchase.checkout_state] || { label: humanize(purchase.checkout_state), tone: 'neutral' as BadgeTone }
            return <li key={purchase.id} className="flex flex-col gap-1 px-4 py-3 sm:flex-row sm:flex-wrap sm:items-center sm:gap-3 sm:px-5" data-purchase-row="">
              <div className="min-w-0 flex-1">
                {purchase.enrollment
                  ? <RecordLink record={{ type: 'student', id: purchase.buyer.id, cohortId: cohort.id }} returnLabel={label} variant="plain" touchTarget className="font-semibold">{purchase.buyer.name}</RecordLink>
                  : <span className="font-semibold text-ink">{purchase.buyer.name}</span>}
                <p className="truncate text-xs text-ink-muted" title={purchase.buyer.email}>{purchase.buyer.email}</p>
              </div>
              <div className="flex flex-wrap items-center gap-x-3 gap-y-1">
                <Badge tone={status.tone}>{status.label}</Badge>
                {purchase.over_capacity && <Badge tone="danger">Over capacity</Badge>}
                <span className="text-sm tabular-nums text-ink">{money(purchase.price_cents)}</span>
                <span className="text-xs text-ink-muted">{purchase.enrollment ? `Enrolled · ${humanize(purchase.enrollment.status)}` : 'No enrollment'}</span>
                <time dateTime={purchase.created_at} className="text-xs tabular-nums text-ink-muted">{formatShortDateTime(purchase.created_at)}</time>
              </div>
              <div className="min-w-0 basis-full space-y-2 text-sm [overflow-wrap:anywhere]">
                {purchase.alerts?.map((alert) => <PaymentAlert key={alert.id} alert={alert} onChecked={result => purchases.updateStatus(purchase.id, alert.id, result)} />)}
                {purchase.checkout_state === 'needs_help' && !purchase.alerts?.some(alert => !alert.resolved_at) && <p>Check the last checkout in Stripe before asking the buyer to pay again.</p>}
                {purchase.checkout_state === 'processing' && <p>Wait for confirmation before taking another payment.</p>}
                {Boolean(purchase.attempts?.length) && <details>
                  <summary className="min-h-11 cursor-pointer py-3 font-semibold text-primary-ink">Payment attempts ({purchase.attempts?.length}) · Purchase #{purchase.id}</summary>
                  <ol className="divide-y divide-line rounded-xl bg-surface px-3">
                    {purchase.attempts?.map((attempt) => <li key={attempt.reference} className="space-y-1 py-3">
                      <p className="font-semibold">{humanize(attempt.outcome)}{attempt.grants_access && ' · Granted access'}</p>
                      <p className="text-xs text-ink-secondary">{formatShortDateTime(attempt.created_at)}{attempt.terms_version && ' · Terms ' + attempt.terms_version}</p>
                      <p className="font-mono text-xs text-ink-secondary">{[attempt.session_id, attempt.intent_id].filter(Boolean).join(' · ') || attempt.reference}</p>
                    </li>)}
                  </ol>
                </details>}
              </div>
            </li>
          })}
        </ul> : <EmptyRow>No one has bought this course yet.</EmptyRow>}
        {(purchases.next || purchases.error) && purchases.rows.length > 0 && (
          <div className="flex flex-wrap items-center justify-between gap-2 border-t border-line px-4 py-3 sm:px-5">
            {purchases.error ? <p role="alert" className="text-sm text-danger-ink">{purchases.error}</p> : <span className="text-xs tabular-nums text-ink-muted">Showing {purchases.rows.length} of {detail.purchases_count}</span>}
            {purchases.next && <Button variant="secondary" size="sm" onClick={() => void purchases.loadMore()} disabled={purchases.loading} data-show-more-purchases="">{purchases.loading ? 'Loading…' : purchases.error ? 'Try again' : 'Show more'}</Button>}
          </div>
        )}
      </Section>
    </RecordLayout>
  </div></ReturnOrigin>
}
