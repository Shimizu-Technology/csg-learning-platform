import type { YouTubeMessage } from './youtubePlayback'

// One run survives pauses, seeks and stream refreshes. Only an end resets it.
export function recordingPlays(report: (id: string) => void) {
  let previous: { time: number; wall: number } | undefined
  let elapsed = 0
  let played = 0
  let counted = false
  let continuous = true
  let duration = 0
  let youtubePlaying = false

  function count() {
    if (counted) return
    counted = true
    report(crypto.randomUUID())
  }
  function sample(time: number, playing: boolean) {
    const wall = performance.now() / 1000
    if (previous) {
      const delta = time - previous.time
      const seconds = wall - previous.wall
      if (delta > 0 && delta <= seconds * 2 + 0.15 && seconds <= 2) {
        elapsed += Math.min(seconds, delta * 4)
        played += delta
        if (elapsed >= 5) count()
      } else if (delta < 0 || delta > 0.15) continuous = false
    } else if (!played && time > 0.25) continuous = false
    previous = playing ? { time, wall } : undefined
  }
  function seek() {
    previous = undefined
    continuous = false
  }
  function end(length: number) {
    if (continuous && length > 0 && length <= 5 && played >= length - 0.1 && played > 0) count()
    elapsed = played = 0
    previous = undefined
    counted = false
    continuous = true
  }
  function youtube({ event, info }: YouTubeMessage) {
    if (event === 'onStateChange') {
      youtubePlaying = info === 1
      if (info === 0) end(duration)
      if (!youtubePlaying) previous = undefined
    }
    if (event !== 'infoDelivery' || !info || typeof info !== 'object') return
    const data = info as { playerState?: number; currentTime?: number; duration?: number }
    if (data.duration) duration = data.duration
    if (typeof data.playerState === 'number') youtubePlaying = data.playerState === 1
    if (typeof data.currentTime === 'number') sample(data.currentTime, youtubePlaying)
  }
  return { sample, seek, end, youtube }
}
