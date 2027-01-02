import { Component, type FocusEvent, type KeyboardEvent, type ReactNode, useEffect, useId, useLayoutEffect, useRef, useState } from 'react'
import MonacoEditor, { type OnMount } from '@monaco-editor/react'
import { Button } from '../ui/Button'
import { Keyboard } from 'lucide-react'
import { detectLanguageFromName } from '../../lib/codeLanguage'
import { ensureMonacoLoaded, getMonacoLoadStatus, PHONE_CODE_EDITOR_QUERY } from '../../lib/monacoLoader'
import { useTheme } from '../../lib/theme'
import { PYTHON_WORKSPACE_LANGUAGE, useEditorTheme } from '../../lib/pythonWorkspaceTheme'
import './pythonWorkspace.css'
import { useMediaQuery } from '../../lib/useMediaQuery'

interface CodeEditorProps {
  value: string
  /** Change alongside an authoritative value, including a reset to the same value. */
  resetKey?: string | number
  onChange?: (value: string) => void
  language?: string
  readOnly?: boolean
  minHeight?: number
  height?: string
  /** Use Monaco's pairing and indentation on phones too, with the usual load fallback. */
  monacoOnTouch?: boolean
  tabMovesFocusOverride?: boolean
  onEditorActivity?: () => void
  ariaLabel?: string
  /** Shows the keyboard hint and Tab-behaviour toggle under an editable editor. */
  showKeyboardHelp?: boolean
  /** Temporarily blocks edits (for example while a submission is sending) without hiding the help row. */
  busy?: boolean
  /** Lesson redesign: source never wraps mid-token. Off keeps the existing editor. */
  wordWrap?: 'on' | 'off'
}

// Derive Monaco language from filename first, then fall back to explicit admin hint.
export function detectLanguage(filename?: string | null, hint?: string | null): string {
  const filenameMatch = filename ? detectLanguageFromName(filename.toLowerCase()) : null
  if (filenameMatch) return filenameMatch

  const hintMatch = hint ? detectLanguageFromName(hint.toLowerCase()) : null
  if (hintMatch) return hintMatch

  return 'ruby' // CSG default — most exercises are Ruby
}

/** Python (PEP 8) and the CSG Python course indent with 4 spaces; the web languages use 2. */
export function indentSizeFor(language?: string | null): number {
  return language === 'python' || language === 'markdown' ? 4 : 2
}

export function languageLabel(language?: string | null): string {
  if (!language) return 'Code'
  const labels: Record<string, string> = { javascript: 'JavaScript', typescript: 'TypeScript', html: 'HTML', css: 'CSS', sql: 'SQL', json: 'JSON' }
  return labels[language] || language.charAt(0).toUpperCase() + language.slice(1)
}

const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])'

function focusOutside(container: HTMLElement | null, direction: 1 | -1): boolean {
  if (!container) return false
  const modal = container.closest<HTMLElement>('[data-app-modal]')
  const scope: ParentNode = modal ?? document
  const all = Array.from(scope.querySelectorAll<HTMLElement>(FOCUSABLE)).filter((el) => !container.contains(el) && el.offsetParent !== null)
  const target = direction === 1
    ? all.find((el) => container.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING) ?? (modal ? all[0] : undefined)
    : [...all].reverse().find((el) => container.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_PRECEDING) ?? (modal ? all.at(-1) : undefined)
  if (!target) return false
  target.focus()
  return document.activeElement === target
}

function prefersLargerText() {
  return typeof window !== 'undefined' && typeof window.matchMedia === 'function' && window.matchMedia('(pointer: coarse)').matches
}

class MonacoErrorBoundary extends Component<{ onError: () => void; children: ReactNode }, { hasError: boolean }> {
  state = { hasError: false }

  static getDerivedStateFromError() {
    return { hasError: true }
  }

  componentDidCatch() {
    this.props.onError()
  }

  render() {
    return this.state.hasError ? null : this.props.children
  }
}

type EditorMode = 'loading' | 'ready' | 'fallback'
const MAX_PENDING_ECHOES = 200

export function CodeEditor({
  value,
  resetKey,
  onChange,
  language = 'ruby',
  readOnly = false,
  minHeight = 200,
  height,
  ariaLabel,
  showKeyboardHelp = false,
  monacoOnTouch = false,
  tabMovesFocusOverride,
  onEditorActivity,
  busy = false,
  wordWrap = 'on',
}: CodeEditorProps) {
  const containerRef = useRef<HTMLDivElement>(null)
  const helpButtonRef = useRef<HTMLButtonElement>(null)
  const tabMovesFocusRef = useRef<{ set: (value: boolean) => void } | null>(null)
  const editorRef = useRef<Parameters<OnMount>[0] | null>(null)
  const latestPropRef = useRef(value)
  const latestResetKeyRef = useRef(resetKey)
  const latestTextRef = useRef(value)
  const pendingEchoesRef = useRef<string[]>([])
  const echoesOverflowedRef = useRef(false)
  const applyingExternalValueRef = useRef(false)
  const [localTabMode, setTabMovesFocus] = useState(false)
  const tabMovesFocus = tabMovesFocusOverride ?? localTabMode
  const largePythonText = useMediaQuery('(max-width: 640px), (any-pointer: coarse)')
  const coarsePointer = useMediaQuery('(pointer: coarse)')
  const phoneViewport = useMediaQuery(PHONE_CODE_EDITOR_QUERY)
  const desiredPreferPlain = !monacoOnTouch && (coarsePointer || phoneViewport)
  const [activePreferPlain, setActivePreferPlain] = useState(desiredPreferPlain)
  const [mode, setMode] = useState<EditorMode>(() => {
    const status = getMonacoLoadStatus()
    if (status === 'ready') return 'ready'
    if (status === 'failed') return 'fallback'
    return 'loading'
  })
  const helpId = useId()
  const textareaId = useId()
  const fallbackNoteId = useId()
  const indentSize = indentSizeFor(language)
  const editable = !readOnly
  const { theme } = useTheme()
  const workspace = monacoOnTouch && language === 'python'
  const editorTheme = useEditorTheme(theme, workspace)
  const reducedMotion = useMediaQuery('(prefers-reduced-motion: reduce)')
  const usePlainTextarea = activePreferPlain || mode === 'fallback'
  const showFallbackNotice = !activePreferPlain && mode === 'fallback'
  const showHelp = showKeyboardHelp && editable && !activePreferPlain

  useLayoutEffect(() => {
    const propChanged = value !== latestPropRef.current
    const reset = resetKey !== latestResetKeyRef.current
    latestPropRef.current = value
    latestResetKeyRef.current = resetKey
    const editor = editorRef.current
    const model = editor?.getModel()
    if (!editor || !model || (!propChanged && !reset)) return

    const pendingEchoes = pendingEchoesRef.current
    const caughtUp = value === latestTextRef.current
    if (!reset && !caughtUp) {
      // After overflow, keep the live buffer until the parent catches up or
      // explicitly resets. An intermediate echo may no longer be recorded.
      if (echoesOverflowedRef.current) return
      const echoIndex = pendingEchoes.indexOf(value)
      if (echoIndex !== -1) {
        pendingEchoes.splice(0, echoIndex + 1)
        return
      }
    }
    pendingEchoes.length = 0
    echoesOverflowedRef.current = false
    if (!reset && caughtUp) return
    if (editor.getValue() === value) return

    applyingExternalValueRef.current = true
    try {
      if (readOnly) {
        editor.setValue(value)
      } else {
        const selections = editor.getSelections()
        model.pushStackElement()
        model.pushEditOperations(selections, [{ range: model.getFullModelRange(), text: value }], () => null)
        model.pushStackElement()
        if (selections?.length) {
          editor.setSelections(selections.map((selection) => {
            const anchor = model.validatePosition({ lineNumber: selection.selectionStartLineNumber, column: selection.selectionStartColumn })
            const cursor = model.validatePosition({ lineNumber: selection.positionLineNumber, column: selection.positionColumn })
            return {
              selectionStartLineNumber: anchor.lineNumber,
              selectionStartColumn: anchor.column,
              positionLineNumber: cursor.lineNumber,
              positionColumn: cursor.column,
            }
          }))
        }
      }
      latestTextRef.current = editor.getValue()
    } finally {
      applyingExternalValueRef.current = false
    }
  }, [value, resetKey, readOnly])

  useEffect(() => {
    tabMovesFocusRef.current?.set(tabMovesFocus)
  }, [tabMovesFocus])

  useEffect(() => {
    // Keep the current input and its selection until the user leaves it.
    if (!busy && !containerRef.current?.contains(document.activeElement)) {
      setActivePreferPlain(desiredPreferPlain)
    }
  }, [busy, desiredPreferPlain])

  useEffect(() => {
    if (desiredPreferPlain || activePreferPlain || mode !== 'loading') return

    let active = true
    ensureMonacoLoaded().then(
      () => { if (active) setMode('ready') },
      () => { if (active) setMode('fallback') },
    )
    return () => { active = false }
  }, [activePreferPlain, desiredPreferPlain, mode])

  const leaveEditor = (): boolean => {
    const help = helpButtonRef.current
    // The help toggle is hidden on touch screens; fall back to the next control.
    if (help && help.offsetParent !== null) {
      help.focus()
      if (document.activeElement === help) return true
    }
    return focusOutside(containerRef.current, 1)
  }

  const handleContainerBlur = (event: FocusEvent<HTMLDivElement>) => {
    const nextFocused = event.relatedTarget
    if (nextFocused instanceof Node && containerRef.current?.contains(nextFocused)) {
      return
    }
    if (!busy && activePreferPlain !== desiredPreferPlain) {
      setActivePreferPlain(desiredPreferPlain)
    }
  }

  // Commands are registered for every editor (Monaco calls onMount once), so an
  // editor that mounts read-only and later becomes editable still lets
  // keyboard users leave it.
  const handleMount: OnMount = (editor, monaco) => {
    // The wrapper creates its model before calling onMount. Catch any prop
    // change that landed in between.
    pendingEchoesRef.current.length = 0
    echoesOverflowedRef.current = false
    applyingExternalValueRef.current = true
    try {
      if (editor.getValue() !== latestPropRef.current) editor.setValue(latestPropRef.current)
      latestTextRef.current = editor.getValue()
    } finally {
      applyingExternalValueRef.current = false
    }
    editorRef.current = editor
    editor.onDidDispose(() => {
      editorRef.current = null
      tabMovesFocusRef.current = null
      pendingEchoesRef.current.length = 0
      echoesOverflowedRef.current = false
    })
    // Monaco shares keybindings across editors. Scope commands so Escape in the
    // first exercise cannot move focus to the last exercise's controls.
    const owner = 'csgEditor' + textareaId.replace(/[^a-zA-Z0-9]/g, '')
    editor.createContextKey(owner, true)
    const tabKey = editor.createContextKey<boolean>('csgTabMovesFocus', false)
    tabMovesFocusRef.current = tabKey
    tabKey.set(tabMovesFocus)
    // Keyboard users must never be trapped: Escape leaves the editor (when no
    // suggestion or find widget is open), and Tab can optionally move focus.
    editor.addCommand(monaco.KeyCode.Escape, () => { leaveEditor() }, `${owner} && !suggestWidgetVisible && !findWidgetVisible && !parameterHintsVisible && !renameInputVisible`)
    editor.addCommand(monaco.KeyCode.Tab, () => { focusOutside(containerRef.current, 1) }, `${owner} && csgTabMovesFocus && !suggestWidgetVisible`)
    editor.addCommand(monaco.KeyMod.Shift | monaco.KeyCode.Tab, () => { focusOutside(containerRef.current, -1) }, `${owner} && csgTabMovesFocus && !suggestWidgetVisible`)
  }

  const handleTextareaKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (event.key === 'Escape' && !event.altKey && !event.ctrlKey && !event.metaKey) {
      if (leaveEditor()) event.preventDefault()
      return
    }
    if (
      event.key === 'Tab' &&
      !event.shiftKey &&
      !event.ctrlKey &&
      !event.metaKey &&
      !event.altKey &&
      !tabMovesFocus &&
      !activePreferPlain &&
      editable &&
      !busy
    ) {
      event.preventDefault()
      const target = event.currentTarget
      const start = target.selectionStart ?? value.length
      const end = target.selectionEnd ?? value.length
      const spaces = ' '.repeat(indentSize)
      const nextValue = `${value.slice(0, start)}${spaces}${value.slice(end)}`
      onChange?.(nextValue)
      const nextCursor = start + spaces.length
      window.requestAnimationFrame(() => {
        target.setSelectionRange(nextCursor, nextCursor)
      })
    }
  }

  const describedBy = [
    showHelp ? helpId : null,
    showFallbackNotice ? fallbackNoteId : null,
  ].filter(Boolean).join(' ') || undefined

  return (
    <div className="min-w-0">
      {activePreferPlain && showKeyboardHelp && ariaLabel && (
        <label htmlFor={textareaId} className="mb-2 block text-sm font-semibold text-ink">{ariaLabel}</label>
      )}
      <div
        ref={containerRef}
        data-code-editor=""
        data-testid={monacoOnTouch && language === 'python' ? 'code-workspace-editor' : undefined}
        onFocusCapture={onEditorActivity}
        onInputCapture={onEditorActivity}
        onBlur={handleContainerBlur}
        onClick={monacoOnTouch && !busy && !readOnly ? (event) => {
          const target = event.target as Element
          if (target.closest('.find-widget, .suggest-widget')) return
          if (target.closest('.view-lines, .editor-scrollable')) editorRef.current?.focus()
        } : undefined}
        className={`min-w-0 rounded-xl overflow-hidden border ${workspace ? 'border-(--py-border) border-t-transparent bg-(--py-code)' : 'border-code-line bg-code-bg'} focus-within:border-focus focus-within:ring-2 focus-within:ring-focus${monacoOnTouch ? ' rounded-t-none [&_.iPadShowKeyboard]:hidden!' : ''}`}
        style={{ minHeight, height: height || minHeight }}
        aria-describedby={!usePlainTextarea ? describedBy : undefined}
      >
        {usePlainTextarea ? (
          <textarea
            id={textareaId}
            aria-label={ariaLabel || `${languageLabel(language)} code`}
            aria-describedby={describedBy}
            value={value}
            onChange={(event) => {
              const target = event.currentTarget
              const input = event.nativeEvent as InputEvent
              // Touch keyboards can insert a newline without an Enter keydown.
              if (language === 'python' && input.inputType === 'insertLineBreak' && !input.isComposing) {
                const before = target.value.slice(0, target.selectionStart)
                const header = /(?:^|\n)([ \t]*)(?:async +)?(?:if|elif|else|for|while|def|class|try|except|finally|with|match|case)\b[^\n]*:[ \t]*\n$/.exec(before)
                if (header) target.setRangeText(header[1] + ' '.repeat(indentSize), target.selectionStart, target.selectionEnd, 'end')
              }
              onChange?.(target.value)
            }}
            onKeyDown={handleTextareaKeyDown}
            readOnly={readOnly}
            disabled={busy}
            autoCapitalize="off"
            autoCorrect="off"
            spellCheck={false}
            wrap={wordWrap === 'off' ? 'off' : 'soft'}
            className={`block h-full w-full min-w-0 resize-none ${workspace ? 'bg-(--py-code) text-(--py-ink) caret-(--py-gold)' : 'bg-code-bg'} p-3 font-mono ${activePreferPlain || (monacoOnTouch && largePythonText) ? 'text-base' : 'text-sm'} leading-relaxed ${workspace ? '' : 'text-code-ink '}focus:outline-none disabled:cursor-not-allowed disabled:opacity-60 ${wordWrap === 'off' ? 'overflow-x-auto whitespace-pre' : 'whitespace-pre-wrap'}`}
          />
        ) : mode === 'ready' ? (
          <MonacoErrorBoundary
            onError={() => setMode('fallback')}
          >
            <MonacoEditor
              height={height || minHeight}
              language={workspace ? PYTHON_WORKSPACE_LANGUAGE : language}
              defaultValue={value}
              {...editorTheme}
              onChange={(v) => {
                if (applyingExternalValueRef.current) return
                const text = v ?? ''
                latestTextRef.current = text
                if (onChange) {
                  const pendingEchoes = pendingEchoesRef.current
                  if (pendingEchoes.length === MAX_PENDING_ECHOES) {
                    pendingEchoes.length = 0
                    echoesOverflowedRef.current = true
                  }
                  if (!echoesOverflowedRef.current) pendingEchoes.push(text)
                  onChange(text)
                }
              }}
              onMount={handleMount}
              options={{
                ...(monacoOnTouch && { ariaLabel: ariaLabel || `${languageLabel(language)} code` }),
                readOnly: readOnly || busy,
                minimap: { enabled: false },
                scrollBeyondLastLine: false,
                // 16px on touch screens keeps iOS from zooming the page when the editor is focused.
                fontSize: (monacoOnTouch ? largePythonText : prefersLargerText()) ? 16 : 14,
                ...(monacoOnTouch && { glyphMargin: false, folding: false, lineNumbersMinChars: 3, lineDecorationsWidth: 8 }),
                lineNumbers: 'on',
                tabSize: indentSize,
                insertSpaces: true,
                detectIndentation: false,
                wordWrap,
                automaticLayout: true,
                padding: { top: 12, bottom: 12 },
                overviewRulerBorder: false,
                hideCursorInOverviewRuler: true,
                scrollbar: { alwaysConsumeMouseWheel: false },
                renderLineHighlight: 'line',
                // Monaco 0.55.1 can reject an in-flight occurrence scan when its model is disposed.
                occurrencesHighlight: 'off',
                contextmenu: true,
                quickSuggestions: !readOnly,
                suggestOnTriggerCharacters: !readOnly,
                'semanticHighlighting.enabled': false,
                ...(workspace && {
                  stickyScroll: { enabled: false },
                  bracketPairColorization: { enabled: true, independentColorPoolPerBracketType: false },
                  cursorWidth: 2, cursorBlinking: reducedMotion ? 'solid' : 'blink',
                  cursorSmoothCaretAnimation: 'off', smoothScrolling: false,
                  quickSuggestions: false, suggestOnTriggerCharacters: false, wordBasedSuggestions: 'off',
                  inlineSuggest: { enabled: false }, parameterHints: { enabled: false },
                }),
              }}
            />
          </MonacoErrorBoundary>
        ) : (
          <div
            role="status"
            aria-live="polite"
            className={`flex h-full w-full items-center justify-center p-4 text-sm ${workspace ? 'text-(--py-muted)' : 'text-ink-muted'}`}
            style={{ minHeight }}
          >
            Loading code editor…
          </div>
        )}
      </div>
      {showFallbackNotice && (
        <p id={fallbackNoteId} role="status" className="mt-2 text-xs text-ink-muted">
          Using the basic code editor — your work still saves and submits normally.
        </p>
      )}
      {showHelp && (
        <div className="mt-2 flex flex-wrap items-center justify-between gap-x-3 gap-y-1 text-xs text-ink-muted">
          <p id={helpId}>
            {languageLabel(language)} · Tab = {indentSize} spaces<span className="pointer-coarse:hidden"> · Press <kbd className="rounded border border-line-strong bg-surface-raised px-1 font-sans">Esc</kbd> to leave the editor</span>
          </p>
          <Button
            ref={helpButtonRef}
            variant="quiet"
            size="sm"
            aria-pressed={tabMovesFocus}
            onClick={() => setTabMovesFocus((current) => !current)}
            className="pointer-coarse:hidden"
          >
            <Keyboard className="h-4 w-4" aria-hidden="true" />
            {tabMovesFocus ? 'Tab moves focus' : 'Tab indents'}
          </Button>
        </div>
      )}
    </div>
  )
}
