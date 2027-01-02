import type { CheckStatus, CheckVerdict } from '@shimizu/hafa-runtime/protocol'

export const NO_VERDICT = 'The check stopped before it could report a result.'

const STATUSES: readonly string[] = ['pass', 'fail', 'skip', 'not_run', 'needs_input', 'timeout', 'error'] satisfies CheckStatus[]

/** Anything that isn't a known result is an error, never a pass. */
export function verdictFrom(status: string, message: string): CheckVerdict {
  if (!STATUSES.includes(status)) return { status: 'error', message: NO_VERDICT }
  return { status: status as CheckStatus, message: message || (status === 'needs_input' ? 'Needs input' : '') }
}
