import { describe, expect, it } from 'vitest'
import { formatBillingMonth, formatMicrodollars, isOverWarningThreshold, usagePercent } from './usageFormat'

describe('formatMicrodollars', () => {
  it('formats zero as $0.00', () => {
    expect(formatMicrodollars(0)).toBe('$0.00')
    expect(formatMicrodollars(-100)).toBe('$0.00')
  })

  it('shows "less than $0.01" for small non-zero amounts that would round to $0.00', () => {
    expect(formatMicrodollars(1)).toBe('less than $0.01')
    expect(formatMicrodollars(250)).toBe('less than $0.01')
    expect(formatMicrodollars(4_999)).toBe('less than $0.01')
  })

  it('rounds to nearest cent at and above half a cent', () => {
    expect(formatMicrodollars(5_000)).toBe('$0.01')
    expect(formatMicrodollars(10_000)).toBe('$0.01')
    expect(formatMicrodollars(14_999)).toBe('$0.01')
    expect(formatMicrodollars(15_000)).toBe('$0.02')
    expect(formatMicrodollars(1_234_567)).toBe('$1.23')
    expect(formatMicrodollars(1_235_000)).toBe('$1.24')
    expect(formatMicrodollars(25_000_000)).toBe('$25.00')
    expect(formatMicrodollars(1_250_005_000)).toBe('$1,250.01')
  })
})

describe('formatBillingMonth', () => {
  it('formats YYYY-MM as Month Year', () => {
    expect(formatBillingMonth('2026-12')).toBe('December 2026')
    expect(formatBillingMonth('2027-01')).toBe('January 2027')
    expect(formatBillingMonth('invalid')).toBe('invalid')
  })
})

describe('usagePercent and isOverWarningThreshold', () => {
  it('computes rounded percentages and handles zero limits safely', () => {
    expect(usagePercent(0, 25_000_000)).toBe(0)
    expect(usagePercent(20_000_000, 25_000_000)).toBe(80)
    expect(usagePercent(21_250_000, 25_000_000)).toBe(85)
    expect(usagePercent(0, 0)).toBe(0)
    expect(usagePercent(1_000, 0)).toBe(100)
  })

  it('evaluates warning threshold in basis points with 80% default', () => {
    expect(isOverWarningThreshold(19_999_999, 25_000_000, 8000)).toBe(false)
    expect(isOverWarningThreshold(20_000_000, 25_000_000, 8000)).toBe(true)
    expect(isOverWarningThreshold(20_000_000, 25_000_000, null)).toBe(true)
    expect(isOverWarningThreshold(20_000_000, null, 8000)).toBe(false)
    expect(isOverWarningThreshold(20_000_000, 0, 8000)).toBe(false)
  })
})
