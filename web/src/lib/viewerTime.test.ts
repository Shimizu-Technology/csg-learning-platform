import { describe, expect, it } from 'vitest'
import { formatForViewer } from './schoolTime'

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
