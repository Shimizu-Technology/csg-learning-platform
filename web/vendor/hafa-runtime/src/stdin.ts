/**
 * Interactive stdin bridge for Run mode. Suspends execution until the host supplies
 * a line via `write()`, or rejects on `abort()`.
 */
export function createStdinBridge(onRequest: (prompt: string) => void) {
  let pending: { resolve: (value: string) => void; reject: (reason: Error) => void } | null = null

  return {
    read(prompt = '') {
      if (pending) return Promise.reject(new Error('Program input is already pending.'))
      onRequest(prompt)
      return new Promise<string>((resolve, reject) => {
        pending = { resolve, reject }
      })
    },
    write(value: string) {
      const request = pending
      pending = null
      request?.resolve(value)
    },
    abort(reason = new Error('Execution stopped.')) {
      const request = pending
      pending = null
      request?.reject(reason)
    },
    isPending() {
      return pending !== null
    },
  }
}

export class NeedsInputError extends Error {
  constructor(message = 'Needs input') {
    super(message)
    this.name = 'NeedsInputError'
  }
}

export type StdinBridge = ReturnType<typeof createStdinBridge>

/**
 * Splits authored check input into discrete lines for one-shot check runs.
 * Completely separate from interactive Run stdin: never prompts or hangs.
 */
export function splitAuthoredInputLines(input?: string | readonly string[]): string[] {
  if (input === undefined) return []
  if (Array.isArray(input)) return [...input]
  if (typeof input !== 'string' || input.length === 0) return []
  const normalized = input.replace(/\r\n/g, '\n')
  const parts = normalized.split('\n')
  if (parts.length > 0 && parts[parts.length - 1] === '') parts.pop()
  return parts
}

/**
 * One-shot synchronous reader for authored check input.
 * Throws `NeedsInputError` immediately when authored input runs out.
 */
export function createAuthoredStdinReader(input?: string | readonly string[]) {
  const lines = splitAuthoredInputLines(input)
  let cursor = 0
  return {
    nextLine(options?: { trailingNewline?: boolean }): string {
      if (cursor >= lines.length) {
        throw new NeedsInputError('Needs input')
      }
      const line = lines[cursor++]
      return options?.trailingNewline ? `${line}\n` : line
    },
    remaining(): number {
      return Math.max(0, lines.length - cursor)
    },
  }
}
