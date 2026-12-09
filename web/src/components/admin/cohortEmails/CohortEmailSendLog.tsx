import { useCallback, useState } from 'react'
import { api } from '../../../lib/api'
import { formatShortDateTime } from '../../../lib/format'
import { humanize } from '../../../lib/glossary'
import { requireSection, SectionBoundary, useSection } from '../../../lib/useSection'
import type { components } from '../../../types/api.generated'
import { Button } from '../../ui/Button'

type Delivery = components['schemas']['CohortEmailHistoryPage']['deliveries'][number]

const outcomes: Record<Delivery['state'], string> = {
  planned: 'Planned',
  held: 'On hold',
  review_required: 'Needs review',
  authorized: 'Attempt in progress',
  retryable_uncertain: 'Acceptance unconfirmed, retry possible',
  accepted: 'Accepted for delivery',
  skipped: 'Skipped',
  failed: 'Failed',
  uncertain: 'Acceptance unconfirmed, retries stopped',
  cancelled: 'Cancelled',
  expired: 'Expired',
}

function HistoryTime({ value }: { value: string | null }) {
  return value ? <time dateTime={value}>{formatShortDateTime(value)}</time> : <span>—</span>
}

// The email's own name, never its internal keys. A manual send says staff sent it.
function occasionLabel(delivery: components['schemas']['CohortEmailHistoryDelivery']) {
  // A generated key (a UUID) means nothing to a reader, so it never stands in for the name.
  const name = delivery.email_name || (/^[0-9a-f]{8}-[0-9a-f]{4}-/i.test(delivery.template_key) ? 'Cohort email' : humanize(delivery.template_key))
  return delivery.source_kind === 'manual' ? `Sent by staff · ${name}` : name
}

function HistoryRow({ delivery }: { delivery: Delivery }) {
  const cell = 'px-3 py-3 align-top'
  if (delivery.scrubbed) {
    return (
      <tr className="border-t border-line">
        <th scope="row" colSpan={4} className={`${cell} text-left font-medium`}>Anonymous recipient</th>
        <td className={cell}>{outcomes[delivery.state]}</td>
      </tr>
    )
  }

  return (
    <tr className="border-t border-line">
      <th scope="row" className={`${cell} max-w-60 text-left font-medium [overflow-wrap:anywhere]`}>
        {delivery.recipient?.name || delivery.recipient?.email || 'Recipient unavailable'}
        {delivery.recipient?.name && <span className="block font-normal text-ink-muted">{delivery.recipient.email}</span>}
      </th>
      <td className={`${cell} max-w-56 [overflow-wrap:anywhere]`}>
        <p className="font-medium">{occasionLabel(delivery)}</p>
        {delivery.variant_key && <p className="mt-1 text-ink-muted">Variant: {delivery.variant_label ?? 'Message variant'}</p>}
      </td>
      <td className={cell}><HistoryTime value={delivery.scheduled_at} /></td>
      <td className={cell}>
        {delivery.attempted_at && <p>First attempt <HistoryTime value={delivery.attempted_at} /></p>}
        {delivery.accepted_at && <p>Accepted <HistoryTime value={delivery.accepted_at} /></p>}
        {delivery.settled_at && !delivery.accepted_at && <p>Recorded <HistoryTime value={delivery.settled_at} /></p>}
        {!delivery.attempted_at && !delivery.settled_at && '—'}
      </td>
      <td className={`${cell} min-w-44`}>
        <p className="font-semibold">{outcomes[delivery.state]}</p>
        {delivery.provider_feedback ? (
          <p className="mt-1 font-medium">{delivery.provider_feedback === 'complained' ? 'Complaint reported' : 'Bounced'}</p>
        ) : (
          <p className="mt-1 text-ink-muted">{delivery.reason_label}</p>
        )}
      </td>
    </tr>
  )
}

export function CohortEmailSendLog({ cohortId, emailEnabled, refreshKey = 0 }: { cohortId: number; emailEnabled: boolean; refreshKey?: number }) {
  const [pages, setPages] = useState<string[]>([])
  const cursor = pages.at(-1)
  const fetchPage = useCallback(async () => requireSection(await api.getCohortEmailHistory(cohortId, { cursor })), [cohortId, cursor])
  const history = useSection(`${cohortId}:${cursor ?? ''}:${refreshKey}`, fetchPage)

  return (
    <section className="app-surface min-w-0 p-5 sm:p-6" aria-labelledby="cohort-email-history">
      <h2 id="cohort-email-history" className="text-lg font-bold text-ink">Cohort email history</h2>
      {!emailEnabled && <p className="mt-1 text-sm text-ink-muted">Cohort email is off. History is read-only.</p>}
      <div className="mt-4">
        <SectionBoundary section={history} label="Cohort email history">
          {history.data && (history.data.deliveries.length === 0 ? (
            <p className="text-sm text-ink-muted">No cohort email deliveries yet.</p>
          ) : (
            <>
              <p className="mb-2 text-sm text-ink-muted lg:hidden">Scroll across to see all delivery details.</p>
              <div
                role="region"
                aria-label="Email deliveries"
                tabIndex={0}
                className="overflow-x-auto rounded-lg border border-line focus-visible:outline-2 focus-visible:outline-offset-2"
              >
                <table className="w-full min-w-[48rem] text-left text-sm text-ink">
                  <thead className="bg-surface-sunken">
                    <tr>
                      {['Recipient', 'Email and variant', 'Planned', 'Actual times', 'Outcome'].map((heading) => (
                        <th key={heading} scope="col" className="whitespace-nowrap px-3 py-2 font-semibold">{heading}</th>
                      ))}
                    </tr>
                  </thead>
                  <tbody>
                    {history.data.deliveries.map((delivery, index) => <HistoryRow key={index} delivery={delivery} />)}
                  </tbody>
                </table>
              </div>
            </>
          ))}
        </SectionBoundary>
        {(pages.length > 0 || history.data?.next_cursor) && (
          <nav aria-label="Email history pages" className="mt-4 flex flex-wrap items-center gap-3">
            <Button variant="secondary" disabled={pages.length === 0} onClick={() => setPages((stack) => stack.slice(0, -1))}>Previous</Button>
            <span className="text-sm text-ink-muted" aria-live="polite">Page {pages.length + 1}</span>
            <Button variant="secondary" disabled={!history.data?.next_cursor} onClick={() => {
              const next = history.data?.next_cursor
              if (next) setPages((stack) => [...stack, next])
            }}>Next</Button>
          </nav>
        )}
      </div>
    </section>
  )
}
