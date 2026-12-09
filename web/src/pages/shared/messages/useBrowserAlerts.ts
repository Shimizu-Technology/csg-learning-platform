import { useEffect, useRef, useState } from 'react';
import { useAuthContext } from '../../../contexts/AuthContext';
import { api } from '../../../lib/api';
import type { PushConfigResponse } from '../../../types/api';
import { afterPushCheckPaint, browserPushEnabled, disablePushNotifications, enablePushNotifications, lookupBrowserSubscription, pushConfigurationHint, pushSupported } from '../../../lib/pushNotifications';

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
    // Without permission this device can't show alerts, so they're off and
    // there's nothing to look up. Skipping the lookup also keeps the page clear
    // of a push service that never answers: a stalled one can block the whole
    // page, which no timeout here can interrupt.
    if (Notification.permission !== 'granted') return
    const cancel = afterPushCheckPaint(async (signal) => {
      const lookup = lookupBrowserSubscription(signal).catch(() => null).then((result) => {
        if (!signal.aborted && result === undefined) setPushMessage(SUBSCRIPTION_UNKNOWN_MESSAGE)
        return result
      })

      try {
        const [config, result] = await Promise.all([
          provided ? { data: providedConfig } : api.getPushConfig(),
          lookup,
        ])
        if (!signal.aborted && result !== undefined) {
          setPushEnabled(browserPushEnabled(config.data, result?.subscription))
          setPushMessage((message) => message === SUBSCRIPTION_UNKNOWN_MESSAGE ? '' : message)
        }
      } catch {
        // Keep the last known setting when the check cannot complete.
      }
    })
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
