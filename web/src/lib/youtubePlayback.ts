import { isPlaybackRate, nearestPlaybackRate, readPlaybackRate, rememberPlaybackRate, subscribePlaybackRate } from './playbackRate'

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
  let observed = 1
  let available: number[] = []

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
    if (!restored && isPlaybackRate(info?.playbackRate)) observed = info.playbackRate
    if (!restored && Array.isArray(info?.availablePlaybackRates) && info.availablePlaybackRates.length) {
      restored = true
      available = info.availablePlaybackRates
      const rate = nearestPlaybackRate(readPlaybackRate(userId), available)
      if (rate !== observed) {
        requested = rate
        command('setPlaybackRate', rate)
      }
    }
    if (requested !== undefined && info?.playbackRate === requested) {
      observed = requested
      requested = undefined
    }
    if (data.event === 'onPlaybackRateChange' && isPlaybackRate(data.info)) {
      const reported = data.info
      // The nearest supported restore can differ from the saved preference.
      if (reported !== requested && (reported !== observed || requested !== undefined)) {
        rememberPlaybackRate(userId, reported)
      }
      observed = reported
      requested = undefined
    }
    onMessage?.(data)
  }
  const listen = () => {
    restored = false
    observed = 1
    requested = undefined
    send({ event: 'listening', id })
    command('addEventListener', 'onStateChange')
    if (onMessage) command('addEventListener', 'onError')
    command('addEventListener', 'onPlaybackRateChange')
  }
  const unsubscribeRate = subscribePlaybackRate(userId, (saved) => {
    if (!restored || !available.length) return
    const rate = nearestPlaybackRate(saved, available)
    // Compare with a speed still on its way, so a quick change back is sent too.
    if (rate === (requested ?? observed)) return
    requested = rate
    command('setPlaybackRate', rate)
  })
  window.addEventListener('message', receive)
  iframe.addEventListener('load', listen)
  listen()
  return () => {
    unsubscribeRate()
    window.removeEventListener('message', receive)
    iframe.removeEventListener('load', listen)
  }
}
