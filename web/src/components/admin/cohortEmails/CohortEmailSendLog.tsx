import { Fragment, useCallback, useState } from 'react'
import { api } from '../../../lib/api'
import { formatShortDateTime } from '../../../lib/format'
import { humanize } from '../../../lib/glossary'
import { requireSection, SectionBoundary, useSection } from '../../../lib/useSection'
import type { components } from '../../../types/api.generated'
import { Button } from '../../ui/Button'

type Delivery = components['schemas']['CohortEmailHistoryPage']['deliveries'][number]
type UnscrubbedDelivery = components['schemas']['CohortEmailHistoryDelivery']

// One-off and other ad hoc email has no library template.
const ONE_OFF_TEMPLATE_KEY = '_ad_hoc'
// An Update's email ("Also email") is keyed by its update.
const UPDATE_OCCURRENCE_PREFIX = 'announcement:'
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

// Break long email addresses cleanly at @ and dot boundaries before falling back to mid-segment wrapping.
function BreakableEmail({ email }: { email: string }) {
  const parts = email.split(/(@|\.)/)
  return (
    <>
      {parts.map((part, index) => {
        if (!part) return null
        if (part === '@') return <Fragment key={index}><wbr />@</Fragment>
        if (part === '.') return <Fragment key={index}>.<wbr /></Fragment>
        return <Fragment key={index}>{part}</Fragment>
      })}
    </>
  )
}

// The email's own name, never its internal keys. A manual send says staff sent it, and an Update email identifies itself.
function occasionLabel(delivery: UnscrubbedDelivery) {
  // A generated key (a UUID) means nothing to a reader, so it never stands in for the name.
  const isUpdate = delivery.template_key === ONE_OFF_TEMPLATE_KEY &&
    (delivery.source_kind === 'announcement' || delivery.occurrence_key?.startsWith(UPDATE_OCCURRENCE_PREFIX))
  const fallbackName = delivery.template_key === ONE_OFF_TEMPLATE_KEY
    ? (isUpdate ? 'Update email' : 'One-off email')
    : (/^[0-9a-f]{8}-[0-9a-f]{4}-/i.test(delivery.template_key) ? 'Cohort email' : humanize(delivery.template_key))
  const name = delivery.email_name || fallbackName
  if (isUpdate) return delivery.email_name ? `Update email · ${delivery.email_name}` : name
  return delivery.source_kind === 'manual' ? `Sent by staff · ${name}` : name
}

function RecipientIdentity({ delivery }: { delivery: UnscrubbedDelivery }) {
  const name = delivery.recipient?.name
  const email = delivery.recipient?.email
  if (name) {
    return (
      <>
        <span className="break-words">{name}</span>
        {email && <span className="block break-words font-normal text-ink-muted"><BreakableEmail email={email} /></span>}
      </>
    )
  }
  if (email) {
    return <span className="break-words"><BreakableEmail email={email} /></span>
  }
  return <>Recipient unavailable</>
}

function DeliveryOccasion({ delivery }: { delivery: UnscrubbedDelivery }) {
  return (
    <>
      <p className="break-words font-medium">{occasionLabel(delivery)}</p>
      {delivery.variant_key && <p className="mt-1 break-words text-ink-muted">Variant: {delivery.variant_label ?? 'Message variant'}</p>}
    </>
  )
}

function ActualTimes({ delivery }: { delivery: UnscrubbedDelivery }) {
  return (
    <>
      {delivery.attempted_at && <p>First attempt <HistoryTime value={delivery.attempted_at} /></p>}
      {delivery.accepted_at && <p>Accepted <HistoryTime value={delivery.accepted_at} /></p>}
      {delivery.settled_at && !delivery.accepted_at && <p>Recorded <HistoryTime value={delivery.settled_at} /></p>}
      {!delivery.attempted_at && !delivery.settled_at && '—'}
    </>
  )
}

function DeliveryOutcome({ delivery }: { delivery: UnscrubbedDelivery }) {
  return (
    <>
      <p className="font-semibold">{outcomes[delivery.state]}</p>
      {delivery.provider_feedback ? (
        <p className="mt-1 font-medium">{delivery.provider_feedback === 'complained' ? 'Complaint reported' : 'Bounced'}</p>
      ) : (
        <p className="mt-1 break-words text-ink-muted">{delivery.reason_label}</p>
      )}
    </>
  )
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
      <th scope="row" className={`${cell} max-w-60 text-left font-medium break-words`}>
        <RecipientIdentity delivery={delivery} />
      </th>
      <td className={`${cell} max-w-56 break-words`}>
        <DeliveryOccasion delivery={delivery} />
      </td>
      <td className={cell}><HistoryTime value={delivery.scheduled_at} /></td>
      <td className={cell}><ActualTimes delivery={delivery} /></td>
      <td className={`${cell} min-w-44`}><DeliveryOutcome delivery={delivery} /></td>
    </tr>
  )
}

function HistoryCard({ delivery }: { delivery: Delivery }) {
  const label = 'text-xs font-semibold text-ink-muted'
  const value = 'mt-0.5 min-w-0 text-sm text-ink'

  if (delivery.scrubbed) {
    return (
      <li className="min-w-0 rounded-xl border border-line bg-surface-raised p-4 text-sm text-ink">
        <dl className="space-y-3">
          <div className="min-w-0">
            <dt className={label}>Recipient</dt>
            <dd className={`${value} font-medium`}>Anonymous recipient</dd>
          </div>
          <div className="min-w-0">
            <dt className={label}>Outcome</dt>
            <dd className={value}>{outcomes[delivery.state]}</dd>
          </div>
        </dl>
      </li>
    )
  }

  return (
    <li className="min-w-0 rounded-xl border border-line bg-surface-raised p-4 text-sm text-ink">
      <dl className="space-y-3">
        <div className="min-w-0">
          <dt className={label}>Recipient</dt>
          <dd className={`${value} font-medium`}><RecipientIdentity delivery={delivery} /></dd>
        </div>
        <div className="min-w-0">
          <dt className={label}>Email and variant</dt>
          <dd className={value}><DeliveryOccasion delivery={delivery} /></dd>
        </div>
        <div className="min-w-0">
          <dt className={label}>Planned</dt>
          <dd className={value}><HistoryTime value={delivery.scheduled_at} /></dd>
        </div>
        <div className="min-w-0">
          <dt className={label}>Actual times</dt>
          <dd className={value}><ActualTimes delivery={delivery} /></dd>
        </div>
        <div className="min-w-0">
          <dt className={label}>Outcome</dt>
          <dd className={value}><DeliveryOutcome delivery={delivery} /></dd>
        </div>
      </dl>
    </li>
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
            <div
              role="region"
              aria-label="Email deliveries"
              tabIndex={0}
              className="focus-visible:outline-2 focus-visible:outline-offset-2 lg:overflow-x-auto lg:rounded-lg lg:border lg:border-line"
            >
              <ul className="space-y-3 lg:hidden">
                {history.data.deliveries.map((delivery, index) => <HistoryCard key={index} delivery={delivery} />)}
              </ul>
              <table className="hidden w-full min-w-[48rem] text-left text-sm text-ink lg:table">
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
