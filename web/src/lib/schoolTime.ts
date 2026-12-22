export interface SchoolTimeConfig { features?: Record<string, boolean>; public_catalog_mode?: string; name?: string; product_name?: string; support_email?: string; site_url?: string | null; time_zone: string; time_zone_label: string }

const LEGACY_SCHOOL_TIME_ZONE = 'Pacific/Guam'

export { LEGACY_SCHOOL_TIME_ZONE as csgTimeZone }
export let schoolTimeZone = LEGACY_SCHOOL_TIME_ZONE
export let schoolTimeZoneLabel = 'ChST'

/** Apply the authoritative session configuration before rendering signed-in pages. */
export function configureSchoolTime(school?: SchoolTimeConfig) {
  const zone = school?.time_zone
  const valid = isValidTimeZone(zone)
  schoolTimeZone = valid ? zone : LEGACY_SCHOOL_TIME_ZONE
  schoolTimeZoneLabel = (valid && school?.time_zone_label) || 'ChST'
}

const canonicalZones = new Map<string, string | null>()

function canonicalZone(zone: string): string | null {
  if (!canonicalZones.has(zone)) {
    try {
      canonicalZones.set(zone, wallFormatter(zone).resolvedOptions().timeZone)
    } catch {
      canonicalZones.set(zone, null)
    }
  }
  return canonicalZones.get(zone) ?? null
}

export function isValidTimeZone(zone: string | null | undefined): zone is string {
  return typeof zone === 'string' && canonicalZone(zone) !== null
}

export function resolveTimeZone(zone?: string | null): string {
  return isValidTimeZone(zone) ? zone : schoolTimeZone
}

export function resolveClassTimeZone(zone?: string | null): string {
  return isValidTimeZone(zone) ? zone : schoolTimeZone
}

export function schoolTimeGenericLabel(zone?: string | null) {
  const resolved = resolveTimeZone(zone)
  if (resolved === LEGACY_SCHOOL_TIME_ZONE) return 'ChST'
  return new Intl.DateTimeFormat('en-US', { timeZone: resolved, timeZoneName: 'shortGeneric' })
    .formatToParts(new Date()).find((part) => part.type === 'timeZoneName')?.value || schoolTimeLocation(resolved)
}

export function schoolTimeDescription(zone?: string | null) {
  const resolved = resolveTimeZone(zone)
  return resolved === LEGACY_SCHOOL_TIME_ZONE ? 'Guam time' : `${schoolTimeGenericLabel(resolved)} time`
}

export function timeZoneDescriptionWithLabel(zone?: string | null) {
  const resolved = resolveTimeZone(zone)
  if (resolved === LEGACY_SCHOOL_TIME_ZONE) return 'Guam time (ChST)'
  const shortGeneric = schoolTimeGenericLabel(resolved)
  const longGeneric = new Intl.DateTimeFormat('en-US', { timeZone: resolved, timeZoneName: 'longGeneric' })
    .formatToParts(new Date()).find((part) => part.type === 'timeZoneName')?.value
  if (longGeneric && longGeneric !== shortGeneric && !longGeneric.includes(`(${shortGeneric})`)) {
    return `${longGeneric} (${shortGeneric})`
  }
  return shortGeneric
}

export function schoolTimeLabel(at = new Date(), zone?: string | null) {
  const resolved = resolveTimeZone(zone)
  if (resolved === LEGACY_SCHOOL_TIME_ZONE) return 'ChST'
  return new Intl.DateTimeFormat('en-US', { timeZone: resolved, timeZoneName: 'short' })
    .formatToParts(at).find((part) => part.type === 'timeZoneName')?.value || (resolved === schoolTimeZone ? schoolTimeZoneLabel : resolved)
}

// Reuse the expensive Intl formatter on Hermes; Guam has no DST and needs none.
const wallFormatters = new Map<string, Intl.DateTimeFormat>()
const fixedOffsets: Record<string, number> = { [LEGACY_SCHOOL_TIME_ZONE]: 10 * 3_600_000, UTC: 0, 'Etc/UTC': 0 }

function wallFormatter(zone: string) {
  let formatter = wallFormatters.get(zone)
  if (!formatter) {
    formatter = new Intl.DateTimeFormat('en-CA', {
      timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit',
      hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
    })
    wallFormatters.set(zone, formatter)
  }
  return formatter
}

// Keep the deployment fallback validated and ready before session data arrives.
canonicalZone(LEGACY_SCHOOL_TIME_ZONE)

function wallTime(at: number, zone: string) {
  if (Object.hasOwn(fixedOffsets, zone)) return at + fixedOffsets[zone]
  const parts = Object.fromEntries(wallFormatter(zone).formatToParts(at).map((part) => [part.type, part.value]))
  // Some engines emit 24 even with h23: it denotes midnight on this date.
  return Date.UTC(+parts.year, +parts.month - 1, +parts.day, +parts.hour % 24, +parts.minute, +parts.second)
}

/** Convert wall time in the target or school zone, rejecting nonexistent DST times; choose the earlier fold. */
export function schoolWallTimeToIso(value: string, zone?: string | null, rollForward = false): string | null {
  const resolved = resolveTimeZone(zone)
  if (/[zZ]|[+-]\d{2}:\d{2}$/.test(value)) {
    const date = new Date(value)
    return Number.isNaN(date.getTime()) ? null : date.toISOString()
  }
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?$/.test(value)) return null
  const wall = Date.parse(`${value}Z`)
  if (!Number.isFinite(wall) || new Date(wall).toISOString().slice(0, 16) !== value.slice(0, 16)) return null
  if (Object.hasOwn(fixedOffsets, resolved)) return new Date(wall - fixedOffsets[resolved]).toISOString()
  // Sample both sides of a transition to find all possible offsets.
  const offsets = [-2, -1, 0, 1, 2].map((day) => {
    const at = wall + day * 86_400_000
    return wallTime(at, resolved) - at
  })
  const candidates = offsets.map((offset) => wall - offset).filter((at) => wallTime(at, resolved) === wall)
  if (candidates.length) return new Date(Math.min(...candidates)).toISOString()
  // Computed calendar boundaries roll through a midnight gap, like Rails zone.local.
  // Staff-typed times keep the strict default and are rejected in a gap.
  if (rollForward) {
    const after = offsets.map((offset) => wall - offset).filter((at) => wallTime(at, resolved) > wall)
    if (after.length) return new Date(Math.min(...after)).toISOString()
  }
  return null
}

export function schoolTimeLocation(zone?: string | null) {
  return resolveTimeZone(zone).split('/').at(-1)!.replaceAll('_', ' ')
}

/** A calendar date in the target or school zone suitable for a date input or date-only comparison. */
export function schoolDateInputValue(at: string | Date, zone?: string | null) {
  const instant = new Date(at).getTime()
  return Number.isFinite(instant) ? new Date(wallTime(instant, resolveTimeZone(zone))).toISOString().slice(0, 10) : ''
}

export function schoolWeekEndsAt(startDate: string, week: number, zone?: string | null) {
  const day = new Date(Date.parse(`${startDate}T00:00:00Z`) + week * 7 * 86_400_000)
  if (Number.isNaN(day.getTime())) return NaN
  const iso = schoolWallTimeToIso(`${day.toISOString().slice(0, 10)}T00:00:00`, zone, true)
  return iso ? Date.parse(iso) : NaN
}

export interface ViewerTimeZone {
  time_zone?: string | null
  time_zone_source?: 'auto' | 'manual' | null
}

let currentViewer: ViewerTimeZone | null = null

export function configureViewerTime(viewer: ViewerTimeZone | null) {
  currentViewer = viewer
}

export function deviceTimeZone() {
  const zone = new Intl.DateTimeFormat().resolvedOptions().timeZone
  return isValidTimeZone(zone) ? zone : undefined
}

export function resolveViewerZone(user = currentViewer, classZone = schoolTimeZone): string {
  return isValidTimeZone(user?.time_zone) ? user.time_zone : deviceTimeZone() ?? resolveClassTimeZone(classZone)
}

export function showsTimeZoneSettings(activationOn: boolean, savedZone?: string | null, deviceZone?: string) {
  return activationOn || [savedZone, deviceZone].some((zone) =>
    isValidTimeZone(zone) && !preservesLegacyViewerTime(schoolTimeZone, zone),
  )
}

export function learnerLocalTime(name: string, zone?: string | null, now = new Date()) {
  if (!isValidTimeZone(zone)) return null
  const clock = new Intl.DateTimeFormat('en-US', { timeZone: zone, hour: 'numeric', minute: '2-digit' }).format(now)
  const viewerClock = new Intl.DateTimeFormat('en-US', { timeZone: resolveViewerZone(), hour: 'numeric', minute: '2-digit' }).format(now)
  return clock === viewerClock ? null : `It's ${clock} for ${name}`
}

const timeZoneNames = new Map<string, string>()

export function timeZoneName(zone: string) {
  if (zone === LEGACY_SCHOOL_TIME_ZONE) return 'Guam time'
  const cached = timeZoneNames.get(zone)
  if (cached !== undefined) return cached

  const name = new Intl.DateTimeFormat('en-US', { timeZone: zone, timeZoneName: 'longGeneric' })
    .formatToParts(new Date()).find((part) => part.type === 'timeZoneName')?.value ?? schoolTimeLocation(zone)
  timeZoneNames.set(zone, name)
  return name
}

const commonTimeZones = [
  LEGACY_SCHOOL_TIME_ZONE, 'Pacific/Honolulu', 'America/Los_Angeles', 'America/Denver',
  'America/Chicago', 'America/New_York', 'Asia/Manila', 'Asia/Tokyo', 'Australia/Sydney', 'UTC',
]

let searchableTimeZones: string[] | undefined

export function matchingTimeZones(search: string) {
  const term = search.trim()
  if (!term) return commonTimeZones

  const query = term.toLowerCase()
  if (!searchableTimeZones) {
    const supported = (Intl as typeof Intl & { supportedValuesOf?: (key: 'timeZone') => string[] }).supportedValuesOf?.('timeZone') ?? []
    searchableTimeZones = [...new Set([...commonTimeZones, ...supported])]
  }
  const exact = searchableTimeZones.find((zone) => zone.toLowerCase() === query) ?? (/^[A-Za-z]/.test(term) ? canonicalZone(term) : null)
  if (exact) return [exact]

  const matches: string[] = []
  for (const zone of searchableTimeZones) {
    if (`${zone.replaceAll('_', ' ')} ${timeZoneName(zone)}`.toLowerCase().includes(query) || zone.toLowerCase().includes(query)) {
      matches.push(zone)
      if (matches.length === 30) break
    }
  }
  return matches
}

export function timeZoneOptionsLabel(zone: string) {
  return `${timeZoneName(zone)} · ${schoolTimeLocation(zone)}`
}

function viewerIsInClassZone(classZone: string, viewerZone: string): boolean {
  const canonical = canonicalZone(classZone)
  return canonical !== null && canonical === canonicalZone(viewerZone)
}

export function formatForViewer(
  instant: Date,
  { classZone, viewerZone, secondaryName, includeDateOutsideWeek = true, now = new Date(Date.now()) }: {
    classZone: string; viewerZone: string; secondaryName?: string; includeDateOutsideWeek?: boolean; now?: Date
  },
): string {
  if (!Number.isFinite(instant.getTime())) return ''
  const school = resolveClassTimeZone(classZone)
  const device = isValidTimeZone(viewerZone) ? viewerZone : school
  const sameZone = viewerIsInClassZone(school, device)
  const compact = (timeZone: string) => {
    let showDate = false
    if (includeDateOutsideWeek && !sameZone) {
      const today = new Date(`${schoolDateInputValue(now, timeZone)}T00:00:00Z`)
      const endOfWeek = today.getTime() + (7 - (today.getUTCDay() + 6) % 7) * 86_400_000
      showDate = instant < now || Date.parse(schoolDateInputValue(instant, timeZone)) >= endOfWeek
    }
    const text = new Intl.DateTimeFormat('en-US', {
      timeZone, weekday: 'short', ...(showDate ? { month: 'short', day: 'numeric' } : {}),
      hour: 'numeric', minute: '2-digit',
    }).format(instant)
    return showDate ? text : text.replace(', ', ' ')
  }

  const viewer = compact(device)
  if (sameZone) return viewer

  const classTime = compact(school)
  if (viewer === classTime) return viewer

  if (secondaryName) {
    const abbreviation = schoolTimeLabel(instant, school)
    const label = /(?:GMT|UTC)[+-]/.test(abbreviation) ? timeZoneName(school) : abbreviation
    return `${viewer} your time · ${secondaryName}'s time ${classTime} ${label}`
  }

  const abbreviation = schoolTimeGenericLabel(school)
  const label = /(?:GMT|UTC)[+-]/.test(abbreviation) ? schoolTimeLocation(school) : abbreviation
  return `${viewer} your time · ${classTime} class time (${label})`
}

/** Preserve the existing single-zone display when the viewer uses the class clock. */
export function preservesLegacyViewerTime(classZone: string, viewerZone: string): boolean {
  return viewerIsInClassZone(classZone, viewerZone)
}
