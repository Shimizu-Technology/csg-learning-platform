import { describe, expect, it, vi } from 'vitest'
import { configureSchoolTime, formatForViewer, matchingTimeZones, resolveClassTimeZone, resolveTimeZone } from './schoolTime'

const guam = 'Pacific/Guam'
const chicago = 'America/Chicago'

describe('school time with viewer-local time', () => {
  it.each([
    ['2027-03-07T22:00:00Z', 'Mon 8:00 AM your time · Sun 4:00 PM class time (CT)'],
    ['2027-03-14T21:00:00Z', 'Mon 7:00 AM your time · Sun 4:00 PM class time (CT)'],
    ['2027-10-31T21:00:00Z', 'Mon 7:00 AM your time · Sun 4:00 PM class time (CT)'],
    ['2027-11-07T22:00:00Z', 'Mon 8:00 AM your time · Sun 4:00 PM class time (CT)'],
  ])('uses the offset on the scheduled date (%s)', (at, expected) => {
    expect(formatForViewer(new Date(at), { classZone: chicago, viewerZone: guam, includeDateOutsideWeek: false })).toBe(expected)
  })

  it('falls back safely for invalid session, class and viewer zones', () => {
    const at = new Date('2027-03-14T21:00:00Z')
    configureSchoolTime({ time_zone: 'Broken/Zone', time_zone_label: 'Broken' })
    try {
      expect(resolveTimeZone()).toBe(guam)
      expect(formatForViewer(at, { classZone: 'Broken/Zone', viewerZone: 'Broken/Zone' })).toBe('Mon 7:00 AM')
      configureSchoolTime({ time_zone: chicago, time_zone_label: 'CT' })
      expect(resolveClassTimeZone('Broken/Zone')).toBe(chicago)
      expect(resolveClassTimeZone('')).toBe(chicago)
      expect(formatForViewer(at, { classZone: 'Broken/Zone', viewerZone: chicago })).toBe('Sun 4:00 PM')
      expect(formatForViewer(at, { classZone: chicago, viewerZone: 'Broken/Zone' })).toBe('Sun 4:00 PM')
    } finally {
      configureSchoolTime()
    }
  })

  it('includes the date by default for past and later-week times only when the zones differ', () => {
    const options = { classZone: chicago, viewerZone: guam, now: new Date('2027-03-14T18:00:00Z') }
    expect(formatForViewer(new Date('2027-03-14T17:00:00Z'), options))
      .toBe('Mon, Mar 15, 3:00 AM your time · Sun, Mar 14, 12:00 PM class time (CT)')
    expect(formatForViewer(new Date('2027-03-21T17:00:00Z'), options))
      .toBe('Mon, Mar 22, 3:00 AM your time · Sun, Mar 21, 12:00 PM class time (CT)')
    expect(formatForViewer(new Date('2027-03-21T17:00:00Z'), { ...options, viewerZone: chicago }))
      .toBe('Sun 12:00 PM')
  })

  it('shows one unlabeled time when the zones match', () => {
    const at = new Date('2027-03-14T21:00:00Z')
    expect(formatForViewer(at, { classZone: guam, viewerZone: guam })).toBe('Mon 7:00 AM')
    expect(formatForViewer(at, { classZone: chicago, viewerZone: 'US/Central' })).toBe('Sun 4:00 PM')
  })

  it('avoids repeating identical wall times from different zones', () => {
    const at = new Date('2027-03-14T21:00:00Z')
    expect(formatForViewer(at, { classZone: 'America/Los_Angeles', viewerZone: 'America/Phoenix', includeDateOutsideWeek: false }))
      .toBe('Sun 2:00 PM')
  })

  it('puts Chicago viewer time first for a Guam class', () => {
    expect(formatForViewer(new Date('2027-11-07T22:00:00Z'), { classZone: guam, viewerZone: chicago, includeDateOutsideWeek: false }))
      .toBe('Sun 4:00 PM your time · Mon 8:00 AM class time (ChST)')
  })
})


it('limits broad time-zone searches and keeps exact IANA IDs accessible', () => {
  expect(matchingTimeZones('a')).toHaveLength(30)
  expect(matchingTimeZones('+01:00')).toEqual([])
  expect(matchingTimeZones('america/denver')).toEqual(['America/Denver'])
  expect(matchingTimeZones('Mountain Time')).toContain('America/Denver')
})


it('does not ask Intl to canonicalize a numeric UTC offset', () => {
  const formatter = vi.spyOn(Intl, 'DateTimeFormat')
  try {
    expect(matchingTimeZones('+02:45')).toEqual([])
    expect(formatter.mock.calls.some(([, options]) => options?.timeZone === '+02:45')).toBe(false)
  } finally {
    formatter.mockRestore()
  }
})
