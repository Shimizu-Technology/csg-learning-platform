import type { FrameKind } from '@shimizu/hafa-runtime/frame-protocol'
import type { FrameSettings } from './frameMain'

export type RuntimeManifest = Record<FrameKind, { folder: string; worker: string; wasm?: string }>

declare const __HAFA_RUNTIME_MANIFEST__: RuntimeManifest
declare const __HAFA_RUNTIME_FRAME_SCRIPT__: string

/**
 * The frame's Content Security Policy. Every kind shares one strict base. Python adds the one
 * module its loader imports. Only `ruby-run` may evaluate strings as JavaScript, which Ruby's
 * bridge needs to wait for typed input.
 */
export function framePolicy(kind: FrameKind, base: string, nonce: string) {
  const extra = kind === 'python' ? ` ${base}pyodide.asm.mjs` : kind === 'ruby-run' ? " 'unsafe-eval'" : ''
  return [
    "default-src 'none'", "base-uri 'none'", "form-action 'none'",
    `script-src 'nonce-${nonce}' 'wasm-unsafe-eval'${extra}`,
    `connect-src ${base}`, 'worker-src blob:',
  ].join('; ')
}

/** The whole document. It holds only fixed code and this build's asset URLs, never learner text. */
export function frameDocument(kind: FrameKind) {
  const { folder, worker, wasm } = __HAFA_RUNTIME_MANIFEST__[kind]
  const base = new URL(import.meta.env.BASE_URL + folder, location.origin).href
  const nonce = Array.from(crypto.getRandomValues(new Uint8Array(16)), byte => byte.toString(16).padStart(2, '0')).join('')
  const settings: FrameSettings = {
    kind, hostOrigin: location.origin, workerUrl: base + worker, assets: wasm ? { wasmUrl: base + wasm } : { indexURL: base },
  }
  const script = `const HAFA_FRAME=${JSON.stringify(settings)};${__HAFA_RUNTIME_FRAME_SCRIPT__}`.replaceAll('</script', '<\\/script')
  return `<!doctype html><meta http-equiv="Content-Security-Policy" content="${framePolicy(kind, base, nonce)}"><script nonce="${nonce}">${script}</script>`
}
