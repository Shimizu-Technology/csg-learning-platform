import { useEffect, useRef, useState } from 'react';
import { useAuthContext } from '../../../contexts/AuthContext';
import { api } from '../../../lib/api';
import type { PushConfigResponse } from '../../../types/api';
import { browserPushEnabled, disablePushNotifications, enablePushNotifications, pushConfigurationHint, pushSupported } from '../../../lib/pushNotifications';

const SUBSCRIPTION_TIMEOUT_MS = 3000
const SUBSCRIPTION_UNKNOWN_MESSAGE = 'Browser alert status couldn’t be checked.'

/**
 * Browser push alerts on this device: whether they're on, and turning them on
 * or off. A page that already loaded the push config (Profile) passes it as
 * `config` (null while it loads) instead of this hook fetching it again.
 */
export function useBrowserAlerts(options: { config?: PushConfigResponse | null } = {}) {
  const { user } = useAuthContext()
  const admin = Boolean(user?.is_admin)
  const [pushEnabled, setPushEnabled] = useState(false)
  const [pushMessage, setPushMessage] = useState('')
  const cancelProbe = useRef<(() => void) | null>(null)
  const provided = 'config' in options
  const providedConfig = options.config

  useEffect(() => {
    if ((provided && !providedConfig) || !pushSupported()) return
    let active = true
    let afterPaint: number | undefined
    let deadline: number | undefined
    let stopWaiting: (() => void) | undefined

    const checkSubscription = async () => {
      let expired = false
      const timeout = new Promise<undefined>((resolve) => {
        stopWaiting = () => resolve(undefined)
        deadline = window.setTimeout(() => {
          expired = true
          setPushMessage(SUBSCRIPTION_UNKNOWN_MESSAGE)
          resolve(undefined)
        }, SUBSCRIPTION_TIMEOUT_MS)
      })
      const lookup = navigator.serviceWorker.ready.then((registration) =>
        active && !expired ? registration.pushManager.getSubscription() : undefined,
      ).catch(() => null)

      try {
        const [config, subscription] = await Promise.all([
          provided ? { data: providedConfig } : api.getPushConfig(),
          Promise.race([lookup, timeout]).finally(() => window.clearTimeout(deadline)),
        ])
        if (active && subscription !== undefined) {
          setPushEnabled(browserPushEnabled(config.data, subscription))
          setPushMessage((message) => message === SUBSCRIPTION_UNKNOWN_MESSAGE ? '' : message)
        }
      } catch {
        if (active && !expired) setPushEnabled(false)
      }
    }

    // A timer queued from the animation frame lets the page paint first.
    const frame = window.requestAnimationFrame(() => {
      afterPaint = window.setTimeout(() => void checkSubscription(), 0)
    })
    const cancel = () => {
      active = false
      window.cancelAnimationFrame(frame)
      window.clearTimeout(afterPaint)
      window.clearTimeout(deadline)
      stopWaiting?.()
    }
    cancelProbe.current = cancel
    return cancel
  }, [provided, providedConfig])

  const handleTogglePush = async () => {
    cancelProbe.current?.()
    setPushMessage('')
    if (pushEnabled) {
      try {
        await disablePushNotifications()
        setPushEnabled(false)
        setPushMessage('Browser alerts are off. Message emails are unchanged.')
      } catch (toggleError) {
        setPushMessage(toggleError instanceof Error ? toggleError.message : 'Could not turn off notifications.')
      }
      return
    }

    if (!pushSupported()) {
      setPushMessage('This browser can’t show alerts. You’ll still get email alerts.')
      return
    }

    const config = await api.getPushConfig()
    if (config.error) {
      setPushMessage('Browser alerts couldn’t be checked. Check your connection and try again.')
      return
    }

    const configured = Boolean(config.data?.configured)
    const publicKey = config.data?.public_key || import.meta.env.VITE_WEB_PUSH_PUBLIC_KEY
    if (!configured || !publicKey) {
      const hint = pushConfigurationHint({
        configured,
        missing: config.data?.missing || [],
        publicKey,
        admin,
      })
      setPushMessage(hint)
      return
    }

    try {
      await enablePushNotifications(publicKey)
      setPushEnabled(true)
      setPushMessage('Browser alerts are on for this device.')
    } catch (toggleError) {
      const detail = toggleError instanceof Error ? toggleError.message : 'Browser push could not be enabled.'
      setPushMessage(detail)
    }
  }

  return { pushEnabled, pushMessage, handleTogglePush }
}

export type BrowserAlerts = ReturnType<typeof useBrowserAlerts>
