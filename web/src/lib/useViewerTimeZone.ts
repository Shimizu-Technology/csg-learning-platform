import { useCallback, useEffect, useRef, useState } from 'react'
import { deviceTimeZone, type ViewerTimeZone } from './schoolTime'

type Source = 'auto' | 'manual'
type Save = (zone: string | null, source: Source, explicit: boolean, signal: AbortSignal) => Promise<void>

export function useViewerTimeZone(account: (ViewerTimeZone & { id: number }) | null, subject: string | null | undefined, save: Save) {
  const [deviceZone, setDeviceZone] = useState(deviceTimeZone)
  const pending = useRef<AbortController | null>(null)

  useEffect(() => () => { pending.current?.abort(); pending.current = null }, [subject])

  const update = useCallback(async (zone: string | null, source: Source, explicit = true) => {
    if (!subject) return
    if (!explicit && pending.current) return
    pending.current?.abort()
    const controller = new AbortController()
    pending.current = controller
    try {
      await save(zone, source, explicit, controller.signal)
    } catch (error) {
      if (!controller.signal.aborted) throw error
    } finally {
      if (pending.current === controller) pending.current = null
    }
  }, [subject, save])

  const id = account?.id
  const savedZone = account?.time_zone
  const source = account?.time_zone_source
  useEffect(() => {
    if (!id || source === undefined || !subject) return
    const sync = () => {
      const zone = deviceTimeZone()
      setDeviceZone(zone)
      if (source !== 'manual' && zone && zone !== savedZone) {
        void update(zone, 'auto', false).catch(() => undefined)
      }
    }
    sync()
    const foreground = () => { if (document.visibilityState === 'visible') sync() }
    document.addEventListener('visibilitychange', foreground)
    return () => document.removeEventListener('visibilitychange', foreground)
  }, [id, savedZone, source, subject, update])

  return { deviceZone, updateTimeZone: subject && source !== undefined ? update : undefined }
}
