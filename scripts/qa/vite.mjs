import { createServer } from '../../web/node_modules/vite/dist/node/index.js'
import { fileURLToPath } from 'node:url'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { sendMedia } from './media-range.mjs'
const web = fileURLToPath(new URL('../../web/', import.meta.url))
const clerkKey = process.env.QA_CLERK_PUBLISHABLE_KEY
if (clerkKey) {
  const { issuerFromPublishableKey } = await import('./native-fixture-clerk.mjs')
  issuerFromPublishableKey(clerkKey)
}
const target = `http://127.0.0.1:${process.env.QA_API_PORT}`
// Real browsers and simulators can't use Playwright routes, so this serves
// .qa-local/synthetic-<version>.mp4 (or synthetic.mp4) for hosted video blocks.
const syntheticVideo = { name: 'synthetic-video-stream', configureServer(server) {
  server.middlewares.use((request, response, next) => {
    const url = new URL(request.url, 'http://localhost')
    if (/^\/api\/v1\/content_blocks\/\d+\/video_stream$/.test(url.pathname)) {
      const version = url.searchParams.get('version_id') || 'default'
      response.setHeader('Content-Type', 'application/json')
      return response.end(JSON.stringify({ stream_url: `/qa-media.mp4?version=${encodeURIComponent(version)}`, expires_at: new Date(Date.now() + 3600000).toISOString(), video_progress: null }))
    }
    if (url.pathname !== '/qa-media.mp4' || url.searchParams.has('clip')) return next()
    const named = fileURLToPath(new URL(`../../.qa-local/synthetic-${(url.searchParams.get('version') || '').replace(/[^\w-]/g, '')}.mp4`, import.meta.url))
    const media = readFileSync(existsSync(named) ? named : fileURLToPath(new URL('../../.qa-local/synthetic.mp4', import.meta.url)))
    sendMedia(request, response, media)
  })
} }
const resolveRecordingClipPath = (url) => {
  const requested = url.searchParams.has('clip')
    ? (url.searchParams.get('clip') ?? '')
    : (process.env.QA_RECORDING_CLIP || 'synthetic.mp4')
  if (!/^[a-z0-9._-]+\.mp4$/i.test(requested)) return null
  return fileURLToPath(new URL(`../../.qa-local/${requested}`, import.meta.url))
}
const recordingUpload = { name: 'synthetic-recording-upload', configureServer(server) {
  server.middlewares.use((request, response, next) => {
    const url = new URL(request.url, 'http://localhost')
    if (url.pathname === '/qa-media.mp4') {
      const hasExplicitClip = url.searchParams.has('clip')
      const named = fileURLToPath(new URL(`../../.qa-local/synthetic-${(url.searchParams.get('version') || '').replace(/[^\w-]/g, '')}.mp4`, import.meta.url))
      const mediaPath = hasExplicitClip
        ? resolveRecordingClipPath(url)
        : (existsSync(named) ? named : resolveRecordingClipPath(url))
      if (!mediaPath || !existsSync(mediaPath)) {
        response.statusCode = 500
        response.setHeader('Content-Type', 'text/plain; charset=utf-8')
        return response.end(`Missing QA recording fixture: ${mediaPath ?? 'invalid clip name'}`)
      }
      const media = readFileSync(mediaPath)
      return sendMedia(request, response, media)
    }
    if (url.pathname !== '/qa-recording-upload') return next()
    if (request.method !== 'POST') {
      response.statusCode = 405
      return response.end()
    }
    const chunks = []
    request.on('data', (chunk) => chunks.push(chunk))
    request.on('end', () => {
      const clipPath = resolveRecordingClipPath(url)
      if (!clipPath || !existsSync(clipPath)) {
        response.statusCode = 500
        response.setHeader('Content-Type', 'text/plain; charset=utf-8')
        return response.end(`Missing QA recording fixture: ${clipPath ?? 'invalid clip name'}`)
      }
      const clip = readFileSync(clipPath)
      response.statusCode = Buffer.concat(chunks).includes(clip) ? 204 : 422
      response.end()
    })
  })
} }
// The demo school's logo stays outside the repository: serve files from a local
// DEMO_SCHOOL_BRAND_DIR at /qa-demo-brand/<file> (api/app/services/demo_school_seed.rb).
const demoBrand = { name: 'demo-school-brand', configureServer(server) {
  server.middlewares.use('/qa-demo-brand', (request, response) => {
    const file = decodeURIComponent(new URL(request.url, 'http://localhost').pathname.slice(1))
    const type = { png: 'image/png', svg: 'image/svg+xml', webp: 'image/webp' }[file.split('.').pop().toLowerCase()]
    const path = join(process.env.DEMO_SCHOOL_BRAND_DIR, file)
    if (!/^[\w.-]+\.(png|svg|webp)$/i.test(file) || !type || !existsSync(path)) {
      response.statusCode = 404
      return response.end()
    }
    response.setHeader('Content-Type', type)
    if (type === 'image/svg+xml') response.setHeader('Content-Security-Policy', "default-src 'none'; style-src 'unsafe-inline'")
    response.end(readFileSync(path))
  })
} }
const server = await createServer({
  root: web, envFile: false,
  plugins: [...(process.env.DEMO_SCHOOL_BRAND_DIR ? [demoBrand] : []), ...(process.env.QA_SYNTHETIC_VIDEO === '1' ? [syntheticVideo] : []), ...(process.env.QA_LESSON_RECORDINGS === '1' ? [recordingUpload] : []), ...(process.env.QA_GITHUB_APP === '1' ? [{ name: 'synthetic-github-authorization', configureServer(server) {
    server.middlewares.use('/qa/github-authorize', (request, response) => {
      const state = new URL(request.url, 'http://localhost').searchParams.get('state') || ''
      const href = '/github-app/authorize?' + new URLSearchParams({ state, code: 'synthetic-code' }).toString()
      response.setHeader('Content-Type', 'text/html; charset=utf-8')
      response.end(`<html lang="en"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Synthetic GitHub authorization</title><main><h1>GitHub authorization — synthetic provider</h1><p>Local QA only. No real GitHub account or credentials.</p><a style="display:inline-block;padding:16px" href="${href.replaceAll('&', '&amp;')}">Continue as app-learner</a></main></html>`)
    })
  } }] : [])],
  resolve: { alias: clerkKey ? {} : { '@clerk/clerk-react': fileURLToPath(new URL('./clerk-stub.tsx', import.meta.url)) }, dedupe: ['react', 'react-dom'] },
  define: {
    'import.meta.env.VITE_CLERK_PUBLISHABLE_KEY': JSON.stringify(clerkKey || 'pk_test_local_qa'),
    'import.meta.env.VITE_API_URL': JSON.stringify(''),
    'import.meta.env.VITE_PUBLIC_POSTHOG_KEY': JSON.stringify(''),
    'import.meta.env.VITE_QA_SIGN_IN_USER': JSON.stringify(process.env.QA_DEMO_SCHOOL ? '23' : '3'),
  },
  server: { host: '127.0.0.1', port: Number(process.env.QA_WEB_PORT), strictPort: true, fs: { allow: [web, fileURLToPath(new URL('./', import.meta.url))] }, proxy: { '/api': { target }, '/cable': { target, ws: true } } },
})
await server.listen()
for (const signal of ['SIGTERM', 'SIGINT']) process.on(signal, async () => { await server.close(); process.exit() })
