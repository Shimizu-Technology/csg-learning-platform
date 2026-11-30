import { describe, expect, it } from 'vitest'
import { configureSchoolTime, formatForViewer, resolveClassTimeZone, resolveTimeZone } from './schoolTime'

const guam = 'Pacific/Guam'
const chicago = 'America/Chicago'

describe('school time with viewer-local time', () => {
  it.each([
    ['2027-03-07T22:00:00Z', 'Mon 8:00 AM your time · Sun 4:00 PM class time (CT)'],
    ['2027-03-14T21:00:00Z', 'Mon 7:00 AM your time · Sun 4:00 PM class time (CT)'],
    ['2027-10-31T21:00:00Z', 'Mon 7:00 AM your time · Sun 4:00 PM class time (CT)'],
    ['2027-11-07T22:00:00Z', 'Mon 8:00 AM your time · Sun 4:00 PM class time (CT)'],
  ])('uses the offset on the scheduled date (%s)', (at, expected) => {
    expect(formatForViewer(new Date(at), { classZone: chicago, viewerZone: guam })).toBe(expected)
  })

  it('falls back safely for invalid session, class and viewer zones', () => {
    const at = new Date('2027-03-14T21:00:00Z')
    configureSchoolTime({ time_zone: 'Broken/Zone', time_zone_label: 'Broken' })
    try {
      expect(resolveTimeZone()).toBe(guam)
      expect(formatForViewer(at, { classZone: 'Broken/Zone', viewerZone: 'Broken/Zone' })).toBe('Mon 7:00 AM')
      configureSchoolTime({ time_zone: chicago, time_zone_label: 'CT' })
      expect(resolveClassTimeZone('Broken/Zone')).toBe(guam)
      expect(formatForViewer(at, { classZone: chicago, viewerZone: 'Broken/Zone' })).toBe('Sun 4:00 PM')
    } finally {
      configureSchoolTime()
    }
  })

  it('includes the calendar date for a past or later-week appointment', () => {
    const options = { classZone: chicago, viewerZone: chicago, includeDateOutsideWeek: true }
    expect(formatForViewer(new Date('2009-12-15T15:00:00Z'), options)).toBe('Tue, Dec 15, 9:00 AM')
    expect(formatForViewer(new Date('2099-12-15T15:00:00Z'), options)).toBe('Tue, Dec 15, 9:00 AM')
  })

  it('shows one unlabeled time when the zones match', () => {
    const at = new Date('2027-03-14T21:00:00Z')
    expect(formatForViewer(at, { classZone: guam, viewerZone: guam })).toBe('Mon 7:00 AM')
    expect(formatForViewer(at, { classZone: chicago, viewerZone: 'US/Central' })).toBe('Sun 4:00 PM')
  })

  it('avoids repeating identical wall times from different zones', () => {
    const at = new Date('2027-03-14T21:00:00Z')
    expect(formatForViewer(at, { classZone: 'America/Los_Angeles', viewerZone: 'America/Phoenix' }))
      .toBe('Sun 2:00 PM')
  })

  it('puts Chicago viewer time first for a Guam class', () => {
    expect(formatForViewer(new Date('2027-11-07T22:00:00Z'), { classZone: guam, viewerZone: chicago }))
      .toBe('Sun 4:00 PM your time · Mon 8:00 AM class time (ChST)')
  })
})
