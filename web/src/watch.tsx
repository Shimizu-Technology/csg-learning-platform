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

function Watch() {
  const [playback, setPlayback] = useState<Playback>()
  const [error, setError] = useState('')
  const [embed, setEmbed] = useState(false)
  const frame = useRef<HTMLIFrameElement>(null)
  const video = useRef<HTMLVideoElement>(null)
  const session = useRef('')
  const [plays] = useState(() => recordingPlays(play_id => {
    const body = { play_id, session_token: session.current }
    void request('play', body).then(response => {
      if (response.status === 422) window.setTimeout(() => { void request('play', body).catch(() => {}) }, 5000)
    }).catch(() => {})
  }))

  useEffect(() => {
    let active = true
    let timer: number
    async function resolve() {
      try {
        if (!/^[\w-]{43}$/.test(token)) return setError('This recording is unavailable.')
        const response = await request('resolve')
        if (!active) return
        if (response.status === 404) return setError('This recording is unavailable.')
        if (!response.ok) throw new Error()
        const next: Playback = await response.json()
        if (!active) return
        session.current = next.session_token
        const player = video.current
        if (player && next.media) {
          const position = player.currentTime
          const resume = !player.paused
          player.onloadedmetadata = () => {
            player.currentTime = position
            if (resume) void player.play().catch(() => {})
          }
        }
        setPlayback(next)
        timer = window.setTimeout(resolve, 270000)
      } catch {
        if (active) setError('Could not load the video. Check your connection and try again.')
      }
    }
    void resolve()
    return () => { active = false; clearTimeout(timer) }
  }, [])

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
        {playback.media && <video controls playsInline preload="metadata" ref={video}
          className="aspect-video w-full rounded-xl bg-media" aria-label="Class recording" src={api + playback.media}
          onPlaying={e => plays.sample(e.currentTarget.currentTime, true)}
          onTimeUpdate={e => { const v = e.currentTarget; plays.sample(v.currentTime, !v.paused && !v.seeking) }}
          onPause={e => plays.sample(e.currentTarget.currentTime, false)}
          onSeeking={plays.seek} onEnded={e => plays.end(e.currentTarget.duration)}
          onError={() => setError('Could not play this recording.')} />}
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
