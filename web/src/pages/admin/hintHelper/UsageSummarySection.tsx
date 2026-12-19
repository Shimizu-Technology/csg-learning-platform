import { useState } from 'react'
import { AlertTriangle, BarChart3, ChevronDown, ChevronUp, PauseCircle, RefreshCw } from 'lucide-react'
import { LoadingSpinner } from '../../../components/shared/LoadingSpinner'
import { Badge } from '../../../components/ui/Badge'
import { Button } from '../../../components/ui/Button'
import { formatShortDate, timeZoneLabel } from '../../../lib/format'
import type { components } from '../../../types/api.generated'
import { formatBillingMonth, formatMicrodollars, isOverWarningThreshold, usagePercent } from './usageFormat'

export type UsageSchool = components['schemas']['StudyHelperReviewUsageSchool']

interface UsageSummarySectionProps {
  schools: UsageSchool[] | null
  loading: boolean
  error: string | null
  onRetry: () => void
}

/**
 * The "This month" section on the platform owner's weekly review: monthly hint
 * helper spend (settled plus held) against each school's budget, the reset
 * date, and learner-sent messages per day over the last 14 school-local days.
 * Loads and fails independently so it never blocks the rest of the page.
 */
export function UsageSummarySection({ schools, loading, error, onRetry }: UsageSummarySectionProps) {
  return (
    <section className="app-surface overflow-hidden" aria-labelledby="review-usage-heading">
      <div className="border-b border-line px-4 py-4 sm:px-6">
        <h2 id="review-usage-heading" className="text-lg font-bold text-ink">This month</h2>
        <p className="mt-1 text-sm text-ink-muted">
          Hint helper spend against each school&apos;s monthly budget and learner messages sent per day.
        </p>
      </div>

      {loading && (
        <div className="px-4 py-6 sm:px-6" role="status">
          <LoadingSpinner message="Loading this month's hint helper usage…" fullScreen={false} />
        </div>
      )}

      {!loading && error && (
        <div className="flex flex-col items-start gap-3 px-4 py-5 sm:flex-row sm:items-center sm:justify-between sm:px-6" role="alert">
          <div className="flex items-start gap-2.5 text-sm text-danger-ink">
            <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
            <p>{error}</p>
          </div>
          <Button variant="secondary" onClick={onRetry} className="shrink-0">
            <RefreshCw className="h-4 w-4" aria-hidden="true" />
            Try again
          </Button>
        </div>
      )}

      {!loading && !error && schools && schools.length === 0 && (
        <p className="px-4 py-5 text-sm text-ink-muted sm:px-6">
          No hint helper budgets, spend, or learner messages yet this month.
        </p>
      )}

      {!loading && !error && schools && schools.length > 0 && (
        <div className="divide-y divide-line">
          {schools.map((entry) => (
            <SchoolUsageBlock key={entry.school.id} entry={entry} />
          ))}
        </div>
      )}
    </section>
  )
}

function SchoolUsageBlock({ entry }: { entry: UsageSchool }) {
  const [showTable, setShowTable] = useState(false)
  const limit = entry.monthly_limit_microdollars
  const hasBudget = limit !== null
  const pct = hasBudget ? usagePercent(entry.committed_microdollars, limit) : null
  const reached = entry.budget_reached
  const overWarning = hasBudget && isOverWarningThreshold(entry.committed_microdollars, limit, entry.warning_threshold_bps)
  const barRatio = hasBudget ? (limit > 0 ? Math.min(Math.max(entry.committed_microdollars / limit, 0), 1) : (entry.committed_microdollars > 0 ? 1 : 0)) : 0

  const barToneClass = entry.dispatch_paused || reached
    ? 'bg-danger-solid'
    : overWarning
      ? 'bg-warning-solid'
      : 'bg-action-primary'

  const days = entry.messages_per_day
  const totalMessages = days.reduce((sum, day) => sum + day.count, 0)
  const maxDayCount = days.reduce((max, day) => Math.max(max, day.count), 0)
  const peakDay = days.reduce((best, day) => (day.count > best.count ? day : best), days[0])
  const todayDay = days[days.length - 1]
  const midDay = days[Math.floor(days.length / 2)]

  const spendLabelId = `usage-spend-label-${entry.school.id}`
  const resetLabel = formatShortDate(entry.reset_date)
  const resetShortLabel = formatShortDate(entry.reset_date, '—', { withYear: false })

  return (
    <article className="space-y-5 px-4 py-5 sm:px-6" data-usage-school={entry.school.id}>
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="min-w-0">
          <h3 className="text-base font-semibold text-ink [overflow-wrap:anywhere]">{entry.school.name}</h3>
          <p className="mt-0.5 text-xs text-ink-muted">
            {formatBillingMonth(entry.billing_month)} · {timeZoneLabel(entry.time_zone)} · Resets {resetLabel}
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {entry.dispatch_paused && (
            <Badge tone="danger" icon={<PauseCircle className="h-3.5 w-3.5" aria-hidden="true" />}>Paused</Badge>
          )}
          {!hasBudget && <Badge tone="neutral">No budget set</Badge>}
          {hasBudget && !entry.dispatch_paused && reached && (
            <Badge tone="danger" multiline icon={<AlertTriangle className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />}>
              Budget reached: paused until {resetShortLabel}
            </Badge>
          )}
          {hasBudget && !entry.dispatch_paused && !reached && overWarning && pct !== null && (
            <Badge tone="warning" icon={<AlertTriangle className="h-3.5 w-3.5" aria-hidden="true" />}>{pct}% of budget</Badge>
          )}
        </div>
      </div>

      {/* Spend against budget */}
      <div className="space-y-3">
        {hasBudget ? (
          <div className="space-y-1.5">
            <div className="flex flex-wrap items-baseline justify-between gap-2">
              <span id={spendLabelId} className="text-sm font-medium text-ink-secondary">
                Spent this month
              </span>
              <span className="text-sm font-semibold text-ink tabular-nums">
                {formatMicrodollars(entry.committed_microdollars)} of {formatMicrodollars(limit)} ({pct}%)
              </span>
            </div>
            <div
              className="h-2.5 w-full overflow-hidden rounded-full bg-line"
              role="progressbar"
              aria-labelledby={spendLabelId}
              aria-valuemin={0}
              aria-valuemax={limit}
              aria-valuenow={Math.min(Math.max(entry.committed_microdollars, 0), limit)}
              aria-valuetext={`${formatMicrodollars(entry.committed_microdollars)} spent of ${formatMicrodollars(limit)} budget (${pct}%)`}
            >
              <div
                className={`h-2.5 origin-left rounded-full transition-transform duration-[var(--duration-local)] ease-out motion-reduce:transition-none ${barToneClass}`}
                style={{ transform: `scaleX(${barRatio})` }}
              />
            </div>
          </div>
        ) : (
          <div className="flex flex-wrap items-baseline justify-between gap-2">
            <span className="text-sm font-medium text-ink-secondary">No budget set</span>
            <span className="text-sm font-semibold text-ink tabular-nums">
              {formatMicrodollars(entry.committed_microdollars)} spent this month
            </span>
          </div>
        )}

        <dl className={`grid grid-cols-2 gap-3 tabular-nums ${hasBudget ? 'sm:grid-cols-4' : 'sm:grid-cols-3'}`}>
          <div className="rounded-xl border border-line bg-surface-sunken px-3 py-2.5">
            <dt className="text-xs font-medium text-ink-muted">Settled</dt>
            <dd className="mt-0.5 text-sm font-semibold text-ink">{formatMicrodollars(entry.settled_microdollars)}</dd>
          </div>
          <div className="rounded-xl border border-line bg-surface-sunken px-3 py-2.5">
            <dt className="text-xs font-medium text-ink-muted">Held</dt>
            <dd className="mt-0.5 text-sm font-semibold text-ink">{formatMicrodollars(entry.held_microdollars)}</dd>
          </div>
          {hasBudget && (
            <div className="rounded-xl border border-line bg-surface-sunken px-3 py-2.5">
              <dt className="text-xs font-medium text-ink-muted">Remaining</dt>
              <dd className="mt-0.5 text-sm font-semibold text-ink">{formatMicrodollars(entry.remaining_microdollars ?? 0)}</dd>
            </div>
          )}
          <div className="rounded-xl border border-line bg-surface-sunken px-3 py-2.5">
            <dt className="text-xs font-medium text-ink-muted">Resets</dt>
            <dd className="mt-0.5 text-sm font-semibold text-ink">{resetLabel}</dd>
          </div>
        </dl>
      </div>

      {/* Learner messages per day (last 14 school-local days) */}
      <div className="space-y-2">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <p className="inline-flex items-center gap-1.5 text-sm font-medium text-ink-secondary">
            <BarChart3 className="h-4 w-4 text-ink-muted" aria-hidden="true" />
            Learner messages per day (last 14 days)
          </p>
          {totalMessages === 0 && (
            <p className="text-xs text-ink-muted tabular-nums">0 messages</p>
          )}
        </div>

        {totalMessages === 0 ? (
          <div className="space-y-1.5">
            <p className="rounded-xl border border-line bg-surface-sunken px-3 py-3 text-sm text-ink-muted">
              No learner messages in the last 14 days.
            </p>
            <p className="text-xs text-ink-muted">
              Messages the helper answered or recorded for staff.
            </p>
          </div>
        ) : (
          <div className="space-y-2">
            <figure className="space-y-1.5">
              <div
                className="rounded-xl border border-line bg-surface-sunken px-3 pt-3 pb-2"
                aria-hidden="true"
              >
                <div className="flex h-20 items-end gap-1 sm:gap-1.5">
                  {days.map((day) => {
                    const heightPct = maxDayCount > 0 ? Math.round((day.count / maxDayCount) * 100) : 0
                    const label = `${formatShortDate(day.date, '—', { withYear: false })}: ${day.count} ${day.count === 1 ? 'message' : 'messages'}`
                    return (
                      <div
                        key={day.date}
                        title={label}
                        className="flex h-full min-w-0 flex-1 items-end"
                      >
                        <div
                          className={day.count > 0 ? 'w-full rounded-t-sm bg-action-primary' : 'h-0.5 w-full rounded-full bg-line-strong'}
                          style={day.count > 0 ? { height: `${Math.max(heightPct, 8)}%` } : undefined}
                        />
                      </div>
                    )
                  })}
                </div>
                <div className="mt-2 flex items-center justify-between text-xs text-ink-muted tabular-nums">
                  <span>{formatShortDate(days[0].date, '—', { withYear: false })}</span>
                  <span>{formatShortDate(midDay.date, '—', { withYear: false })}</span>
                  <span>Today</span>
                </div>
              </div>
              <figcaption className="text-xs text-ink-muted tabular-nums">
                {totalMessages} {totalMessages === 1 ? 'message' : 'messages'} over 14 days · Peak {peakDay.count} ({formatShortDate(peakDay.date, '—', { withYear: false })}) · Today {todayDay.count}
              </figcaption>
            </figure>

            <p className="text-xs text-ink-muted">
              Messages the helper answered or recorded for staff.
            </p>

            <div>
              <button
                type="button"
                aria-expanded={showTable}
                aria-controls={`usage-days-table-${entry.school.id}`}
                onClick={() => setShowTable((open) => !open)}
                className="inline-flex min-h-11 items-center gap-1.5 rounded-xl px-2 text-xs font-semibold text-ink-secondary hover:bg-surface-hover hover:text-ink focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-focus"
              >
                {showTable ? (
                  <>
                    <ChevronUp className="h-4 w-4" aria-hidden="true" />
                    Hide daily counts
                  </>
                ) : (
                  <>
                    <ChevronDown className="h-4 w-4" aria-hidden="true" />
                    Show daily counts
                  </>
                )}
              </button>

              {showTable && (
                <table
                  id={`usage-days-table-${entry.school.id}`}
                  className="mt-2 w-full text-left text-xs tabular-nums"
                >
                  <caption className="sr-only">
                    Daily learner messages sent to the hint helper for {entry.school.name} over the last 14 days
                  </caption>
                  <thead>
                    <tr className="border-b border-line text-ink-muted">
                      <th scope="col" className="py-1.5 pr-3 font-semibold">Date</th>
                      <th scope="col" className="py-1.5 font-semibold">Learner messages</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-line">
                    {days.map((day) => (
                      <tr key={day.date}>
                        <th scope="row" className="py-1.5 pr-3 font-medium text-ink">
                          {formatShortDate(day.date)}
                        </th>
                        <td className="py-1.5 text-ink">{day.count}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}
            </div>
          </div>
        )}
      </div>
    </article>
  )
}
