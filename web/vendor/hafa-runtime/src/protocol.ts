export type RuntimeLanguage = 'python' | 'ruby' | 'javascript'
export interface RuntimeFile { path: string; content: string }
export type RunMode = 'interactive' | 'oneshot'
export interface RunLimits { executionMs: number; startupMs: number; outputChars: number }

export interface RunRequest {
  id: string
  language: RuntimeLanguage
  mode: RunMode
  entryPath: string
  files: RuntimeFile[]
  /** One-shot runs only. Absent means empty. */
  stdin?: string
  limits: RunLimits
  /** Added by the frame, never by the host page. */
  assets: { indexURL?: string; wasmUrl?: string }
}

export type RunOutcome = 'ok' | 'program_error' | 'stopped' | 'output_limit' | 'needs_input'

export type RunEvent =
  | { type: 'started'; id: string; bootId: string }
  | { type: 'output'; id: string; stream: 'stdout' | 'stderr'; text: string }
  | { type: 'input_request'; id: string; prompt: string }
  | {
      type: 'finished'; id: string; outcome: RunOutcome; exitCode: number; stdout: string; stderr: string
      traceback?: string; fullTraceback?: string; location?: { path: string; line: number }; durationMs: number
    }
  | { type: 'error'; id: string; kind: 'load_failed' | 'validation' | 'input_unsupported' | 'internal'; message: string }
  | { type: 'timeout'; id: string; phase: 'startup' | 'execution'; limitMs: number }

export type CheckStatus = 'pass' | 'fail' | 'skip' | 'not_run' | 'needs_input' | 'timeout' | 'error'
export interface CheckVerdict { status: CheckStatus; message: string }

export class RunnerValidationError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'RunnerValidationError'
  }
}
