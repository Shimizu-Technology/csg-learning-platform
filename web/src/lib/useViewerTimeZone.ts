import { useCallback, useEffect, useRef, useState } from 'react'
import { deviceTimeZone, type ViewerTimeZone } from './schoolTime'

const PASSIVE_DEBOUNCE_MS = 400
const PASSIVE_FAILURE_COOLDOWN_MS = 60_000

type Source = 'auto' | 'manual'
type Save = (zone: string | null, source: Source, explicit: boolean, signal: AbortSignal) => Promise<void>

export function useViewerTimeZone(account: (ViewerTimeZone & { id: number }) | null, subject: string | null | undefined, save: Save) {
  const [deviceZone, setDeviceZone] = useState(deviceTimeZone)
  const pending = useRef<AbortController | null>(null)

  const retryAfter = useRef(new Map<string, number>())

  useEffect(() => {
    const failures = retryAfter.current
    return () => {
      pending.current?.abort()
      pending.current = null
      failures.clear()
    }
  }, [subject])

  const update = useCallback(async (zone: string | null, source: Source, explicit = true) => {
    if (!subject) return
    if (!explicit && (pending.current || (zone && (retryAfter.current.get(zone) ?? 0) > Date.now()))) return
    pending.current?.abort()
    const controller = new AbortController()
    pending.current = controller
    try {
      await save(zone, source, explicit, controller.signal)
    } catch (error) {
      if (controller.signal.aborted) return
      if (!explicit && zone) {
        const rejected = error instanceof Error && 'status' in error && error.status === 422
        retryAfter.current.set(zone, rejected ? Infinity : Date.now() + PASSIVE_FAILURE_COOLDOWN_MS)
      }
      throw error
    } finally {
      if (pending.current === controller) pending.current = null
    }
  }, [subject, save])

  const id = account?.id
  const savedZone = account?.time_zone
  const source = account?.time_zone_source
  useEffect(() => {
    if (!id || source === undefined || !subject) return
    let debounce: ReturnType<typeof setTimeout> | undefined
    const sync = () => {
      clearTimeout(debounce)
      const zone = deviceTimeZone()
      setDeviceZone(zone)
      if (source !== 'manual' && zone && zone !== savedZone) {
        debounce = setTimeout(() => {
          void update(zone, 'auto', false).catch(() => undefined)
        }, PASSIVE_DEBOUNCE_MS)
      }
    }
    sync()
    const foreground = () => { if (document.visibilityState === 'visible') sync() }
    document.addEventListener('visibilitychange', foreground)
    return () => {
      clearTimeout(debounce)
      document.removeEventListener('visibilitychange', foreground)
    }
  }, [id, savedZone, source, subject, update])

  return { deviceZone, updateTimeZone: subject && source !== undefined ? update : undefined }
}
