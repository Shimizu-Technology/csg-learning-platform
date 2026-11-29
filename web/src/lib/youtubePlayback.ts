import { isPlaybackRate, nearestPlaybackRate, readPlaybackRate, rememberPlaybackRate } from './playbackRate'

export type YouTubeMessage = { event: string; info?: unknown; id?: number | string }

type YouTubePlaybackInfo = {
  availablePlaybackRates?: number[]
  playbackRate?: number
}

export function connectYouTubePlayback(
  iframe: HTMLIFrameElement,
  id: number | string,
  userId: number | undefined,
  onMessage?: (data: YouTubeMessage) => void,
) {
  const origin = new URL(iframe.src).origin
  const send = (data: object) => iframe.contentWindow?.postMessage(JSON.stringify(data), origin)
  const command = (func: string, ...args: unknown[]) => send({ event: 'command', func, args })
  let restored = false
  let requested: number | undefined
  let observed: number | undefined

  const receive = (event: MessageEvent) => {
    if (event.origin !== origin || event.source !== iframe.contentWindow) return
    let data: YouTubeMessage
    try {
      data = typeof event.data === 'string' ? JSON.parse(event.data) : event.data
    } catch {
      return
    }
    if (!data || typeof data.event !== 'string') return
    const delivery = data.event === 'initialDelivery' || data.event === 'infoDelivery'
    const info = delivery ? data.info as YouTubePlaybackInfo | undefined : undefined
    if (!restored && Array.isArray(info?.availablePlaybackRates) && info.availablePlaybackRates.length) {
      restored = true
      observed = info.playbackRate
      const rate = nearestPlaybackRate(readPlaybackRate(userId), info.availablePlaybackRates)
      if (rate !== observed) {
        requested = rate
        command('setPlaybackRate', rate)
      }
    }
    const reported = data.event === 'onPlaybackRateChange' ? data.info : info?.playbackRate
    if (restored && isPlaybackRate(reported) && reported !== observed) {
      observed = reported
      // The nearest supported rate can differ from the saved preference.
      if (reported !== requested) rememberPlaybackRate(userId, reported)
      requested = undefined
    }
    onMessage?.(data)
  }
  const listen = () => {
    restored = false
    observed = undefined
    requested = undefined
    send({ event: 'listening', id })
    command('addEventListener', 'onStateChange')
    command('addEventListener', 'onPlaybackRateChange')
  }
  window.addEventListener('message', receive)
  iframe.addEventListener('load', listen)
  listen()
  return () => {
    window.removeEventListener('message', receive)
    iframe.removeEventListener('load', listen)
  }
}
