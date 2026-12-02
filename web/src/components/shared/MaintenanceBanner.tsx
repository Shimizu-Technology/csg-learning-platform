import { useEffect } from 'react'
import { Wrench } from 'lucide-react'
import { useAuthContext } from '../../contexts/AuthContext'
import { api } from '../../lib/api'
import { isVisiblePage } from '../../lib/backgroundActivity'
import { formatMaintenanceMessage, refreshMaintenanceStatus, useMaintenanceMode } from '../../lib/maintenance'

interface MaintenanceBannerProps {
  className?: string
}

/**
 * Calm site-wide notice shown whenever the API reports writer-pause maintenance mode.
 * Renders nothing when maintenance is off.
 */
export function MaintenanceBanner({ className = '' }: MaintenanceBannerProps) {
  const maintenance = useMaintenanceMode()
  const { user, deviceZone } = useAuthContext()

  if (!maintenance.active) return null

  const viewerZone = user?.time_zone || deviceZone || null
  const text = formatMaintenanceMessage(maintenance, viewerZone)

  return (
    <div
      role="status"
      aria-live="polite"
      data-testid="maintenance-banner"
      className={`border-b border-warning-line bg-warning-soft px-4 py-3 text-warning-ink sm:px-6 lg:px-8 ${className}`}
    >
      <div className="mx-auto flex max-w-6xl items-start gap-2.5 text-sm leading-snug">
        <Wrench className="mt-0.5 h-4 w-4 shrink-0 text-warning-solid" aria-hidden="true" />
        <p className="min-w-0 flex-1 font-medium break-words">{text}</p>
      </div>
    </div>
  )
}

/**
 * Polls GET /api/v1/maintenance lightly on load, tab focus, and while active so
 * open tabs learn about maintenance promptly and clear the banner once writes resume.
 */
export function MaintenanceWatcher() {
  const maintenance = useMaintenanceMode()

  useEffect(() => {
    const check = (force = false) => {
      if (typeof api.getMaintenanceStatus !== 'function') return
      if (typeof document !== 'undefined' && !isVisiblePage(document.visibilityState)) return
      void refreshMaintenanceStatus(() => api.getMaintenanceStatus(), { minIntervalMs: 15_000, force })
    }

    check(true)
    const onFocus = () => check(false)
    const onVisibilityChange = () => check(false)
    window.addEventListener('focus', onFocus)
    document.addEventListener('visibilitychange', onVisibilityChange)

    const intervalMs = maintenance.active ? 30_000 : 120_000
    const intervalId = globalThis.setInterval(() => check(false), intervalMs)

    return () => {
      window.removeEventListener('focus', onFocus)
      document.removeEventListener('visibilitychange', onVisibilityChange)
      globalThis.clearInterval(intervalId)
    }
  }, [maintenance.active])

  return null
}
