import { expect, it } from 'vitest'
import { helpPeriodText } from './helpPeriod'

it('names the exact Guam boundary before opening, while active and after expiry', () => {
  const end = '2031-03-03T14:00:00Z'
  expect(helpPeriodText({ support_expires_if_opened_now: end })).toBe('Your help period starts when you first open the course. If you open it now, it ends on Mar 4, 2031, 12:00 AM ChST.')
  expect(helpPeriodText({ support_expires_at: end, ended: false })).toBe('Your help period ends on Mar 4, 2031, 12:00 AM ChST.')
  expect(helpPeriodText({ support_expires_at: end, ended: true })).toBe('Your help period ended on Mar 4, 2031, 12:00 AM ChST.')
})
