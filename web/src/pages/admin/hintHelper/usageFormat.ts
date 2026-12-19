const USD_FORMATTER = new Intl.NumberFormat('en-US', {
  style: 'currency',
  currency: 'USD',
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
})

const BILLING_MONTH_PATTERN = /^\d{4}-(0[1-9]|1[0-2])$/
const DEFAULT_WARNING_THRESHOLD_BPS = 8000

/**
 * Formats a microdollar amount (1 USD = 1,000,000 microdollars) rounded to
 * cents. Non-zero amounts that round to $0.00 (1..4,999 microdollars) render
 * as "less than $0.01" so real spend never looks like zero.
 */
export function formatMicrodollars(microdollars: number): string {
  const safe = Number.isFinite(microdollars) && microdollars > 0 ? microdollars : 0
  if (safe === 0) return '$0.00'
  const cents = Math.round(safe / 10_000)
  if (cents === 0) return 'less than $0.01'
  return USD_FORMATTER.format(cents / 100)
}

/** Formats a "YYYY-MM" billing month as "December 2026". */
export function formatBillingMonth(billingMonth: string): string {
  if (!BILLING_MONTH_PATTERN.test(billingMonth)) return billingMonth
  const date = new Date(`${billingMonth}-01T00:00:00Z`)
  if (Number.isNaN(date.getTime())) return billingMonth
  return date.toLocaleDateString('en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' })
}

/** Whole-number percentage of budget committed. */
export function usagePercent(committedMicrodollars: number, monthlyLimitMicrodollars: number): number {
  const committed = Math.max(0, committedMicrodollars)
  if (monthlyLimitMicrodollars <= 0) return committed > 0 ? 100 : 0
  return Math.round((committed / monthlyLimitMicrodollars) * 100)
}

/** Whether committed spend has reached or passed the school's warning threshold. */
export function isOverWarningThreshold(
  committedMicrodollars: number,
  monthlyLimitMicrodollars: number | null,
  warningThresholdBps: number | null,
): boolean {
  if (monthlyLimitMicrodollars === null || monthlyLimitMicrodollars <= 0) return false
  const threshold = warningThresholdBps ?? DEFAULT_WARNING_THRESHOLD_BPS
  return Math.max(0, committedMicrodollars) * 10_000 >= monthlyLimitMicrodollars * threshold
}
