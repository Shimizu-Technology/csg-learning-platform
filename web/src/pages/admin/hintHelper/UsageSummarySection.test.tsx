// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { UsageSummarySection, type UsageSchool } from './UsageSummarySection'

function makeDays(counts: number[]): UsageSchool['messages_per_day'] {
  const padded = Array.from({ length: 14 }, (_, idx) => counts[idx] ?? 0)
  return padded.map((count, idx) => {
    const day = String(7 + idx).padStart(2, '0')
    return { date: `2026-12-${day}`, count }
  })
}

function schoolUsage(overrides: Partial<UsageSchool> = {}): UsageSchool {
  return {
    school: { id: 1, name: 'Chicago Academy' },
    billing_month: '2026-12',
    time_zone: 'America/Chicago',
    reset_date: '2027-01-01',
    reset_at: '2027-01-01T00:00:00-06:00',
    monthly_limit_microdollars: 25_000_000,
    warning_threshold_bps: 8000,
    settled_microdollars: 8_250_000,
    held_microdollars: 750_000,
    committed_microdollars: 9_000_000,
    remaining_microdollars: 16_000_000,
    dispatch_paused: false,
    messages_per_day: makeDays([0, 2, 4, 1, 0, 5, 3, 2, 0, 8, 6, 4, 3, 4]),
    ...overrides,
  }
}

let host: HTMLDivElement
let root: Root

beforeEach(() => {
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})

afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
})

async function render(props: Parameters<typeof UsageSummarySection>[0]) {
  await act(async () => root.render(<UsageSummarySection {...props} />))
}

describe('UsageSummarySection', () => {
  it('shows loading state cleanly without blocking', async () => {
    await render({ schools: null, loading: true, error: null, onRetry: vi.fn() })
    expect(host.textContent).toContain('This month')
    expect(host.textContent).toContain("Loading this month's hint helper usage")
  })

  it('shows error state with retry button', async () => {
    const onRetry = vi.fn()
    await render({ schools: null, loading: false, error: 'Usage service unavailable.', onRetry })
    expect(host.querySelector('[role="alert"]')?.textContent).toContain('Usage service unavailable.')
    const retry = host.querySelector('button')!
    expect(retry.textContent).toContain('Try again')
    await act(async () => retry.click())
    expect(onRetry).toHaveBeenCalledTimes(1)
  })

  it('renders normal spend, labelled progress bar, held amount, reset date, and accessible bar chart with text equivalent', async () => {
    await render({ schools: [schoolUsage()], loading: false, error: null, onRetry: vi.fn() })
    const text = host.textContent ?? ''
    expect(text).toContain('Chicago Academy')
    expect(text).toContain('$9.00 of $25.00 (36%)')
    expect(text).toContain('Settled$8.25')
    expect(text).toContain('Held$0.75')
    expect(text).toContain('Remaining$16.00')
    expect(text).toContain('Jan 1, 2027')
    expect(text).toContain('42 messages')
    expect(text).not.toMatch(/anthropic|claude|openai/i)

    const bar = host.querySelector('[role="progressbar"]')!
    expect(bar.getAttribute('aria-valuemin')).toBe('0')
    expect(bar.getAttribute('aria-valuemax')).toBe('25000000')
    expect(bar.getAttribute('aria-valuenow')).toBe('9000000')
    expect(bar.getAttribute('aria-valuetext')).toContain('$9.00 spent of $25.00 budget (36%)')

    // Accessible 14-day table is always present (sr-only until expanded) and toggles visible on click.
    const table = host.querySelector('table')!
    expect(table.className).toContain('sr-only')
    expect(table.querySelectorAll('tbody tr').length).toBe(14)

    const toggle = host.querySelector<HTMLButtonElement>('button[aria-expanded]')!
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    expect(toggle.className).toContain('min-h-11')
    await act(async () => toggle.click())
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    expect(table.className).not.toContain('sr-only')
  })

  it('renders over-80% warning badge and paused/budget-reached states', async () => {
    await render({
      schools: [
        schoolUsage({
          school: { id: 1, name: 'Near Cap School' },
          settled_microdollars: 20_500_000,
          held_microdollars: 1_000_000,
          committed_microdollars: 21_500_000,
          remaining_microdollars: 3_500_000,
        }),
        schoolUsage({
          school: { id: 2, name: 'Paused School' },
          dispatch_paused: true,
        }),
      ],
      loading: false,
      error: null,
      onRetry: vi.fn(),
    })

    const nearCap = host.querySelector('[data-usage-school="1"]')!
    expect(nearCap.textContent).toContain('86% of budget')
    expect(nearCap.querySelector('.bg-warning-solid')).not.toBeNull()

    const paused = host.querySelector('[data-usage-school="2"]')!
    expect(paused.textContent).toContain('Paused')
    expect(paused.querySelector('.bg-danger-solid')).not.toBeNull()
  })

  it('renders "No budget set" while still showing spend, including "less than $0.01" for tiny non-zero spend', async () => {
    await render({
      schools: [
        schoolUsage({
          monthly_limit_microdollars: null,
          warning_threshold_bps: null,
          remaining_microdollars: null,
          settled_microdollars: 2_500,
          held_microdollars: 1_000,
          committed_microdollars: 3_500,
        }),
      ],
      loading: false,
      error: null,
      onRetry: vi.fn(),
    })

    expect(host.querySelector('[role="progressbar"]')).toBeNull()
    const text = host.textContent ?? ''
    expect(text).toContain('No budget set')
    expect(text).toContain('less than $0.01 spent this month')
    expect(text).toContain('Settledless than $0.01')
    expect(text).toContain('Heldless than $0.01')
  })

  it('renders empty message state and empty schools state', async () => {
    await render({
      schools: [schoolUsage({ messages_per_day: makeDays([]) })],
      loading: false,
      error: null,
      onRetry: vi.fn(),
    })
    expect(host.textContent).toContain('No learner messages in the last 14 days.')
    expect(host.querySelector('figure')).toBeNull()

    await render({ schools: [], loading: false, error: null, onRetry: vi.fn() })
    expect(host.textContent).toContain('No hint helper budgets, spend, or learner messages yet this month.')
  })

  it('renders one block per school when several schools are returned', async () => {
    await render({
      schools: [
        schoolUsage({ school: { id: 1, name: 'Alpha School' } }),
        schoolUsage({ school: { id: 2, name: 'Beta School' }, time_zone: 'Asia/Tokyo' }),
      ],
      loading: false,
      error: null,
      onRetry: vi.fn(),
    })

    expect(host.querySelectorAll('[data-usage-school]').length).toBe(2)
    expect(host.textContent).toContain('Alpha School')
    expect(host.textContent).toContain('Beta School')
  })
})
