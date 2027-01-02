import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode, type RefObject } from 'react'
import DOMPurify from 'dompurify'
import { Check, Copy } from 'lucide-react'
import { analyticsLanguage, captureProductEvent } from '../../lib/analytics'
import { copyText } from '../../lib/clipboard'

const LANGUAGE_LABELS: Record<string, string> = {
  bash: 'Bash', sh: 'Shell', shell: 'Shell', zsh: 'Shell', console: 'Terminal', terminal: 'Terminal',
  css: 'CSS', html: 'HTML', xml: 'XML', erb: 'ERB', js: 'JavaScript', javascript: 'JavaScript', jsx: 'JSX',
  json: 'JSON', py: 'Python', python: 'Python', rb: 'Ruby', ruby: 'Ruby', sql: 'SQL',
  ts: 'TypeScript', typescript: 'TypeScript', tsx: 'TSX', md: 'Markdown', markdown: 'Markdown', text: 'Text', plaintext: 'Text',
  yaml: 'YAML', yml: 'YAML',
}

const ALIASES: Record<string, string> = { js: 'javascript', ts: 'typescript', py: 'python', rb: 'ruby' }

// Only the table's own entries: a label such as "__proto__" or "constructor"
// must not resolve to an inherited Object property.
function lookup(table: Record<string, string>, key: string) {
  return Object.hasOwn(table, key) ? table[key] : undefined
}

export function codeLanguageLabel(language: string) {
  const key = language.trim().toLowerCase()
  return lookup(LANGUAGE_LABELS, key) || language.trim()
}

/** Leading and trailing blank lines are noise in every surface; inner blank lines stay. */
function trimBlankLines(code: string) {
  return code.replace(/^(?:[ \t]*\n)+|(?:\n[ \t]*)+$/g, '')
}

type CodeSurface = 'message' | 'lesson' | 'submission'

function CopyCodeButton({ code, language, surface, beside }: { code: string; language: string; surface: CodeSurface; beside: boolean }) {
  const [state, setState] = useState<'idle' | 'copied' | 'failed'>('idle')
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null)
  useEffect(() => () => { if (timer.current) clearTimeout(timer.current) }, [])

  const copy = useCallback(() => {
    void copyText(code).then((copied) => {
      if (copied) captureProductEvent('code_block_copied', { surface, language: analyticsLanguage(language) })
      setState(copied ? 'copied' : 'failed')
      if (timer.current) clearTimeout(timer.current)
      timer.current = setTimeout(() => setState('idle'), copied ? 2000 : 4000)
    })
  }, [code, language, surface])

  return (
    <button
      type="button"
      onClick={copy}
      data-state={state}
      aria-label={state === 'idle' ? 'Copy code' : undefined}
      className={`inline-flex min-h-8 shrink-0 items-center gap-1.5 rounded-lg px-2 text-xs font-semibold text-ink-secondary transition-colors after:absolute after:-inset-1.5 after:content-[''] hover:bg-ink/5 hover:text-ink focus-visible:outline-2 focus-visible:outline-focus data-[state=copied]:text-success-ink data-[state=failed]:bg-warning-soft data-[state=failed]:text-warning-ink relative ${beside ? 'm-1.5' : ''}`}
    >
      {state === 'copied'
        ? <><Check className="h-3.5 w-3.5" aria-hidden="true" /><span>Copied</span></>
        : state === 'failed'
          ? <span>Copy failed — select the code instead</span>
          : <><Copy className="h-3.5 w-3.5" aria-hidden="true" /><span>Copy</span></>}
      {/* The 32px button gets a 44px hit area from the ::after above. */}
      <span className="sr-only" aria-live="polite">{state === 'copied' ? 'Copied' : ''}</span>
    </button>
  )
}

/**
 * True once the element comes within a screen of the viewport, so the
 * highlighter chunk loads only for code someone may read. Without
 * IntersectionObserver (old browsers, tests) it is true straight away.
 */
function useNearViewport(ref: RefObject<HTMLElement | null>, enabled: boolean) {
  const [near, setNear] = useState(() => typeof IntersectionObserver === 'undefined')
  useEffect(() => {
    const element = ref.current
    if (!enabled || near || !element) return
    const observer = new IntersectionObserver((entries) => {
      if (entries.some((entry) => entry.isIntersecting)) setNear(true)
    }, { rootMargin: '100% 0px' })
    observer.observe(element)
    return () => observer.disconnect()
  }, [enabled, near, ref])
  return near
}

/**
 * The one code block (design spec §8) for lessons, messages, submissions,
 * grading, feedback, help replies and updates: language label and Copy in a
 * header, monospace that scrolls sideways instead of wrapping (so a 390px
 * phone never wraps mid-token), optional line numbers for submissions and
 * grading, and syntax colors (the syntax-* tokens, both themes) for labeled
 * languages once the highlighter has loaded.
 */
export function CodeBlock({
  code,
  language = '',
  surface = 'lesson',
  size = 'default',
  lineNumbers = false,
  label,
  showCopy = true,
  headerAction,
  className = '',
}: {
  code: string
  language?: string
  /** Analytics surface for the Copy event. */
  surface?: CodeSurface
  /** "compact" is the chat size: 13.5px text, and single-line snippets without a label drop the header. */
  size?: 'default' | 'compact'
  /** On for submissions and grading (spec §8). Numbers are not selected or copied with the code. */
  lineNumbers?: boolean
  /** Header text instead of the language name, such as a filename. */
  label?: string
  /** Show the built-in Copy button. Pass false when the caller provides its own copy action. */
  showCopy?: boolean
  /** Optional control placed beside Copy in the header. */
  headerAction?: ReactNode
  className?: string
}) {
  const text = useMemo(() => trimBlankLines(code), [code])
  // Callers can pass text from content (a fence label); anything but a string is no language.
  const name = (typeof language === 'string' ? language : '').trim().split(/\s+/)[0] || ''
  const highlightName = lookup(ALIASES, name.toLowerCase()) || name.toLowerCase()
  const [highlighted, setHighlighted] = useState<{ source: string; html: string } | null>(null)
  const blockRef = useRef<HTMLDivElement>(null)
  const nearViewport = useNearViewport(blockRef, Boolean(highlightName))

  useEffect(() => {
    if (!highlightName || !nearViewport) return
    let active = true
    void import('../../lib/highlight')
      .then(({ highlightCode }) => {
        const html = highlightCode(text, highlightName)
        // hljs escapes the code itself; sanitize anyway so only class-named spans reach the DOM.
        if (active && html !== null) setHighlighted({ source: text, html: DOMPurify.sanitize(html, { ALLOWED_TAGS: ['span'], ALLOWED_ATTR: ['class'] }) })
      })
      .catch(() => { /* Plain code is a fine fallback. */ })
    return () => { active = false }
  }, [highlightName, nearViewport, text])

  const headerless = size === 'compact' && !name && !label && !text.includes('\n')
  const html = highlighted?.source === text ? highlighted.html : null
  const title = label || (name ? codeLanguageLabel(name) : 'Code')
  const lineCount = lineNumbers ? text.split('\n').length : 0
  const regionLabel = name || label ? `${title} code` : 'Code'
  const fontSize = size === 'compact' ? 'text-[13.5px]' : 'text-sm'
  // Submitted work and solutions can run to thousands of lines; keep grading controls in reach.
  const bounded = surface === 'submission' ? 'max-h-[min(70vh,40rem)] overflow-y-auto' : ''

  const codeElement = html !== null
    ? <code className={`hljs language-${highlightName}`} dangerouslySetInnerHTML={{ __html: html }} />
    : <code>{text}</code>

  return (
    <div ref={blockRef} className={`code-block my-3 max-w-full overflow-hidden rounded-xl border border-code-line bg-code-bg text-code-ink ${headerless ? 'flex items-start' : ''} ${className}`.trim()} data-language={name || undefined}>
      {!headerless && (
        <div className="flex h-9 items-center gap-2 border-b border-code-line bg-code-header pl-3 pr-1.5">
          <span className="min-w-0 flex-1 truncate font-sans text-xs font-semibold text-ink-muted">{title}</span>
          {headerAction}
          {showCopy && <CopyCodeButton code={text} language={name} surface={surface} beside={false} />}
        </div>
      )}
      {lineNumbers ? (
        // The gutter stays put while long lines scroll sideways.
        <div
          tabIndex={0}
          role="region"
          aria-label={regionLabel}
          className={`flex min-w-0 overflow-x-auto font-mono leading-[1.6] [tab-size:4] focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-focus ${fontSize} ${bounded}`}
        >
          <pre aria-hidden="true" data-line-numbers className="sticky left-0 m-0 shrink-0 select-none border-r border-code-line bg-code-bg py-3 pl-3 pr-2.5 text-right tabular-nums text-code-gutter">
            {Array.from({ length: lineCount }, (_, index) => index + 1).join('\n')}
          </pre>
          <pre className="m-0 min-w-0 flex-1 whitespace-pre px-3.5 py-3">{codeElement}</pre>
        </div>
      ) : (
        <pre
          tabIndex={0}
          aria-label={regionLabel}
          className={`m-0 min-w-0 flex-1 overflow-x-auto whitespace-pre px-3.5 py-3 font-mono leading-[1.6] [tab-size:4] focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-focus ${fontSize} ${bounded}`}
        >
          {codeElement}
        </pre>
      )}
      {/* A one-line snippet keeps Copy beside the code, so it never covers text that scrolls. */}
      {headerless && showCopy && <CopyCodeButton code={text} language={name} surface={surface} beside />}
    </div>
  )
}
