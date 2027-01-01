import { useEffect, useRef, useState } from 'react'
import type { components } from './types/api.generated'
import { createRoot } from 'react-dom/client'
import { recordingPlays } from './lib/recordingPlays'
import { connectYouTubePlayback } from './lib/youtubePlayback'
import '@fontsource-variable/manrope'
import './index.css'

const api = import.meta.env.VITE_API_URL || ''
const token = location.hash.slice(1)
type Playback = components['schemas']['GuestRecording']

function request(action: string, body: Record<string, string> = {}) {
  return fetch(`${api}/api/v1/public_recording/${action}`, {
    method: 'POST', credentials: 'omit', cache: 'no-store', referrerPolicy: 'no-referrer',
    headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ token, ...body }),
  })
}

async function resolve(): Promise<Playback> {
  if (!/^[\w-]{43}$/.test(token)) throw new Error('This recording is unavailable.')
  const response = await request('resolve')
  if (response.status === 404) throw new Error('This recording is unavailable.')
  if (!response.ok) throw new Error('Could not load the video. Check your connection and try again.')
  return response.json()
}

// Refresh the URL in reserve. An open S3 transfer can continue past expiry.
function renewUpload(player: HTMLVideoElement, fail: (message: string) => void) {
  const lifetime = 270_000
  let expires = Date.now() + lifetime
  let spare: string | undefined
  let pending: Promise<void> | undefined
  let recovering = false
  let active = true

  function refresh() {
    pending ??= resolve().then(next => {
      if (!next.media) throw new Error('This recording is unavailable.')
      spare = next.media
      expires = Date.now() + lifetime
    }).catch(error => {
      spare = undefined
      if (active) fail(error.message)
    }).finally(() => { pending = undefined })
    return pending
  }

  function progress() {
    if (!player.paused && Date.now() >= expires) void refresh()
  }

  async function resume() {
    if (recovering || (!player.error && !spare && Date.now() < expires)) return
    recovering = true
    const position = player.currentTime
    player.pause()
    if (!spare || Date.now() >= expires) await refresh()
    if (!active || !spare) return
    player.addEventListener('loadedmetadata', () => { player.currentTime = position }, { once: true })
    player.src = spare
    spare = undefined
    void player.play().catch(() => {
      if (player.error && active) fail('Could not play this recording.')
      else recovering = false
    })
  }

  function started() { recovering = false }
  function retry() {
    if (recovering) return fail('Could not play this recording.')
    void resume()
  }
  player.addEventListener('timeupdate', progress)
  player.addEventListener('play', resume)
  player.addEventListener('playing', started)
  player.addEventListener('error', retry)
  return () => {
    active = false
    player.removeEventListener('timeupdate', progress)
    player.removeEventListener('play', resume)
    player.removeEventListener('playing', started)
    player.removeEventListener('error', retry)
  }
}

function Watch() {
  const [playback, setPlayback] = useState<Playback>()
  const [error, setError] = useState('')
  const [embed, setEmbed] = useState(false)
  const frame = useRef<HTMLIFrameElement>(null)
  const video = useRef<HTMLVideoElement>(null)
  const [plays] = useState(() => recordingPlays(play_id => {
    void request('play', { play_id }).catch(() => {})
  }))

  useEffect(() => {
    let active = true
    void resolve().then(next => {
      if (active) setPlayback(next)
    }).catch(error => {
      if (active) setError(error.message)
    })
    return () => { active = false }
  }, [])

  useEffect(() => {
    const player = video.current
    if (!player || !playback?.media) return
    return renewUpload(player, setError)
  }, [playback])

  useEffect(() => {
    if (embed && frame.current) {
      return connectYouTubePlayback(frame.current, 'guest', undefined, message => {
        if (message.event === 'onError') setError('This video cannot play here.')
        plays.youtube(message)
      })
    }
  }, [embed, plays])

  return <article className="mx-auto max-w-4xl px-4 py-10 text-ink sm:px-8 sm:py-20">
    <h1 className="mb-6 font-display text-4xl sm:text-5xl">Class recording</h1>
    {error ? <div role="alert" className="space-y-4"><p>{error}</p><button className="min-h-11 rounded-md bg-action-primary px-5 font-semibold text-on-action" onClick={() => location.reload()}>Try again</button></div>
      : !playback ? <p role="status">Loading recording…</p>
      : <>
        {playback.media && <video controls playsInline preload="none" ref={video}
          className="aspect-video w-full rounded-xl bg-media" aria-label="Class recording" src={playback.media}
          onPlaying={e => plays.sample(e.currentTarget.currentTime, true)}
          onTimeUpdate={e => { const v = e.currentTarget; plays.sample(v.currentTime, !v.paused && !v.seeking) }}
          onPause={e => plays.sample(e.currentTarget.currentTime, false)}
          onSeeking={plays.seek} onEnded={e => plays.end(e.currentTarget.duration)} />}
        {playback.youtube && (embed ?
          <iframe ref={frame} className="aspect-video w-full rounded-xl bg-media" allowFullScreen title="Class recording"
            referrerPolicy="origin" src={`https://www.youtube-nocookie.com/embed/${playback.youtube}?enablejsapi=1&rel=0&origin=${location.origin}`} />
          : <button className="min-h-11 rounded-md bg-action-primary px-5 font-semibold text-on-action" onClick={() => setEmbed(true)}>Load YouTube player</button>)}
        <p className="mt-5 text-sm leading-6 text-ink-secondary">We count plays anonymously. Watching here does not update course progress. {playback.youtube && 'Loading the player connects to YouTube.'}</p>
      </>}
    <a href="/privacy" className="app-link mt-2 inline-flex min-h-11 items-center text-sm">Privacy policy</a>
  </article>
}

window.addEventListener('hashchange', () => location.reload())
window.addEventListener('pageshow', event => { if (event.persisted) location.reload() })
createRoot(document.getElementById('root')!).render(<Watch />)
