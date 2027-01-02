// @vitest-environment jsdom
import { act, useEffect, useLayoutEffect, useRef, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { renderToStaticMarkup } from 'react-dom/server'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

type Position = { lineNumber: number; column: number }
type Selection = {
  selectionStartLineNumber: number
  selectionStartColumn: number
  positionLineNumber: number
  positionColumn: number
}

const { editorProps, loaderState, mediaState, throwOnMonaco, delayedMonaco } = vi.hoisted(() => ({
  editorProps: [] as Array<Record<string, unknown>>,
  loaderState: {
    status: 'ready' as 'idle' | 'loading' | 'ready' | 'failed',
    ensureMonacoLoaded: vi.fn<() => Promise<unknown>>(),
  },
  mediaState: {
    coarse: false,
    phone: false,
  },
  throwOnMonaco: { active: false },
  delayedMonaco: {
    active: false,
    mountDelay: 0,
    text: '',
    type: vi.fn<(text: string) => void>(),
    backspace: vi.fn(),
    undo: vi.fn(),
    redo: vi.fn(),
    setSelections: vi.fn<(selections: Selection[]) => void>(),
    setValue: vi.fn<(text: string) => void>(),
  },
}))

function DelayedMonaco({ value, defaultValue, onChange, onMount }: {
  value?: string
  defaultValue?: string
  onChange: (text: string) => void
  onMount: (editor: unknown, monaco: unknown) => void
}) {
  const onChangeRef = useRef(onChange)
  useLayoutEffect(() => { onChangeRef.current = onChange }, [onChange])
  const [editor] = useState(() => {
    const undoStack: string[] = []
    const redoStack: string[] = []
    let selections: Selection[] = []
    const replace = (text: string) => {
      delayedMonaco.text = text
      onChangeRef.current(text)
    }
    const edit = (text: string) => {
      undoStack.push(delayedMonaco.text)
      redoStack.length = 0
      replace(text)
    }
    const step = (from: string[], to: string[]) => {
      const text = from.pop()
      if (text === undefined) return
      to.push(delayedMonaco.text)
      replace(text)
    }
    const model = {
      getFullModelRange: () => ({}),
      pushEditOperations: (_selection: unknown, edits: { text: string }[]) => edit(edits[0].text),
      pushStackElement: () => {},
      validatePosition: ({ lineNumber, column }: Position) => {
        const lines = delayedMonaco.text.split('\n')
        const line = Math.min(lineNumber, lines.length)
        return { lineNumber: line, column: Math.min(column, lines[line - 1].length + 1) }
      },
    }
    return {
      edit,
      undo: () => step(undoStack, redoStack),
      redo: () => step(redoStack, undoStack),
      getValue: () => delayedMonaco.text,
      setValue: delayedMonaco.setValue.mockImplementation((text) => {
        undoStack.length = 0
        redoStack.length = 0
        replace(text)
      }),
      getModel: () => model,
      getSelections: () => selections,
      setSelections: delayedMonaco.setSelections.mockImplementation((next) => { selections = next }),
      createContextKey: () => ({ set: () => {} }),
      addCommand: () => {},
      onDidDispose: () => {},
    }
  })
  const [initial] = useState(() => ({
    text: value ?? defaultValue ?? '',
    mount: onMount,
  }))

  useEffect(() => {
    delayedMonaco.text = initial.text
    delayedMonaco.type.mockImplementation((text) => editor.edit(delayedMonaco.text + text))
    delayedMonaco.backspace.mockImplementation(() => editor.edit(delayedMonaco.text.slice(0, -1)))
    delayedMonaco.undo.mockImplementation(editor.undo)
    delayedMonaco.redo.mockImplementation(editor.redo)
    const mount = () => initial.mount(editor, { KeyCode: { Escape: 9, Tab: 2 }, KeyMod: { Shift: 1024 } })
    if (!delayedMonaco.mountDelay) {
      mount()
      return
    }
    const timer = setTimeout(mount, delayedMonaco.mountDelay)
    return () => clearTimeout(timer)
  }, [editor, initial])

  useEffect(() => {
    if (value === undefined) return
    // The wrapper's controlled write happens later and does not emit onChange.
    const timer = setTimeout(() => { delayedMonaco.text = value }, 10)
    return () => clearTimeout(timer)
  }, [value])

  return null
}

vi.mock('@monaco-editor/react', () => ({
  default: (props: Record<string, unknown> & Parameters<typeof DelayedMonaco>[0]) => {
    if (throwOnMonaco.active) throw new Error('Monaco render boom')
    editorProps.push(props)
    if (delayedMonaco.active) return <DelayedMonaco {...props} />
    return <textarea data-fake-monaco="true" aria-label="Fake Monaco input" value={props.value ?? props.defaultValue ?? ''} onChange={(e) => props.onChange(e.target.value)} />
  },
}))

vi.mock('../../lib/monacoLoader', () => ({
  PHONE_CODE_EDITOR_QUERY: '(max-width: 639px)',
  getMonacoLoadStatus: () => loaderState.status,
  ensureMonacoLoaded: loaderState.ensureMonacoLoaded,
}))

vi.mock('../../lib/useMediaQuery', () => ({
  useMediaQuery: (query: string) => {
    if (query === '(pointer: coarse)') return mediaState.coarse
    if (query === '(max-width: 639px)') return mediaState.phone
    return false
  },
}))

import { CodeEditor, detectLanguage, indentSizeFor } from './CodeEditor'

beforeEach(() => {
  editorProps.length = 0
  loaderState.status = 'ready'
  loaderState.ensureMonacoLoaded.mockReset()
  loaderState.ensureMonacoLoaded.mockResolvedValue({ editor: {} })
  mediaState.coarse = false
  mediaState.phone = false
  throwOnMonaco.active = false
  delayedMonaco.active = false
  delayedMonaco.mountDelay = 0
  delayedMonaco.type.mockReset()
  delayedMonaco.setSelections.mockReset()
  delayedMonaco.setValue.mockReset()
})

afterEach(() => {
  vi.useRealTimers()
  document.body.innerHTML = ''
})

describe('CodeEditor indentation', () => {
  it('indents Python with 4 spaces and web languages with 2', () => {
    expect(indentSizeFor('python')).toBe(4)
    expect(indentSizeFor('ruby')).toBe(2)
    expect(indentSizeFor('javascript')).toBe(2)
  })

  it('passes the language indent to Monaco and labels it for learners', () => {
    const html = renderToStaticMarkup(<CodeEditor value="" language="python" showKeyboardHelp />)
    const options = editorProps[0].options as Record<string, unknown>
    expect(options.tabSize).toBe(4)
    expect(options.insertSpaces).toBe(true)
    expect(options.detectIndentation).toBe(false)
    expect(html).toContain('Python · Tab = 4 spaces')
    expect(html).toContain('Esc')
    expect(html).toContain('Tab indents')
  })

  it('omits keyboard help for read-only editors', () => {
    const html = renderToStaticMarkup(<CodeEditor value="x" language="python" readOnly showKeyboardHelp />)
    expect(html).not.toContain('Tab indents')
  })

  it('detects pilot filenames', () => {
    expect(detectLanguage('budget_decision.py')).toBe('python')
    expect(detectLanguage('plan.md')).toBe('markdown')
  })
})

describe('CodeEditor keyboard escape', () => {
  function fakeMonaco() {
    const commands: Array<{ keybinding: number; handler: () => void; context?: string }> = []
    const contextKey = { value: false, set(next: boolean) { this.value = next } }
    const editor = {
      getValue: () => '',
      onDidDispose: () => {},
      createContextKey: () => contextKey,
      addCommand: (keybinding: number, handler: () => void, context?: string) => { commands.push({ keybinding, handler, context }) },
    }
    const monaco = { KeyCode: { Escape: 9, Tab: 2 }, KeyMod: { Shift: 1024 } }
    return { commands, contextKey, editor, monaco }
  }

  it('registers Escape, Tab, and Shift+Tab even for an editor that mounts read-only', async () => {
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<><CodeEditor value="" language="python" readOnly showKeyboardHelp /><button type="button">After editor</button></>) })
    const fake = fakeMonaco()
    ;(editorProps.at(-1)!.onMount as (editor: unknown, monaco: unknown) => void)(fake.editor, fake.monaco)
    expect(fake.commands.map((command) => command.keybinding)).toEqual([9, 2, 1024 | 2])

    // Escape falls back to the next focusable control when no help toggle is visible.
    // jsdom has no layout, so mark the following button as rendered.
    const after = Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'After editor')!
    Object.defineProperty(after, 'offsetParent', { configurable: true, get: () => document.body })
    fake.commands[0].handler()
    expect(document.activeElement?.textContent).toBe('After editor')
    act(() => root.unmount())
    container.remove()
  })

  it('toggles Tab-moves-focus through the context key and aria-pressed', async () => {
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<CodeEditor value="" language="python" showKeyboardHelp />) })
    const fake = fakeMonaco()
    ;(editorProps.at(-1)!.onMount as (editor: unknown, monaco: unknown) => void)(fake.editor, fake.monaco)
    const toggle = container.querySelector('button[aria-pressed]') as HTMLButtonElement
    expect(toggle.getAttribute('aria-pressed')).toBe('false')
    await act(async () => { toggle.click() })
    expect(toggle.getAttribute('aria-pressed')).toBe('true')
    expect(fake.contextKey.value).toBe(true)
    act(() => root.unmount())
    container.remove()
  })
})

describe('CodeEditor Monaco synchronization', () => {
  let root: ReturnType<typeof createRoot>
  const onChange = vi.fn<(text: string) => void>()
  const render = (value: string, { readOnly = false, resetKey }: { readOnly?: boolean; resetKey?: number } = {}) => act(() => {
    root.render(<CodeEditor value={value} onChange={onChange} readOnly={readOnly} resetKey={resetKey} />)
  })

  beforeEach(() => {
    vi.useFakeTimers()
    delayedMonaco.active = true
    onChange.mockClear()
    root = createRoot(document.createElement('div'))
  })

  afterEach(() => act(() => root.unmount()))

  it('keeps newer Monaco keystrokes when React commits an older echo, then applies external values silently', async () => {
    await render('starter')
    await act(() => vi.advanceTimersByTime(10))
    expect(delayedMonaco.text).toBe('starter')
    delayedMonaco.type('a')
    const firstEcho = onChange.mock.lastCall![0]
    delayedMonaco.type('b')
    await render(firstEcho)
    await act(() => vi.advanceTimersByTime(10))
    delayedMonaco.type('c')

    expect(onChange.mock.lastCall).toEqual(['starterabc'])
    await render('starterabc')
    await render('restored draft')
    expect(delayedMonaco.text).toBe('restored draft')
    await render('starter', { readOnly: true })
    expect(delayedMonaco.text).toBe('starter')
    expect(delayedMonaco.setValue).toHaveBeenCalledWith('starter')
    expect(onChange.mock.calls).toEqual([['startera'], ['starterab'], ['starterabc']])
  })

  it('keeps the full text when duplicate edits arrive as separate echoes', async () => {
    await render('a')
    delayedMonaco.type('b')
    delayedMonaco.backspace()
    delayedMonaco.type('b')
    delayedMonaco.type('c')
    for (const echo of ['ab', 'a', 'ab']) await render(echo)
    expect(delayedMonaco.text).toBe('abc')
    expect(onChange.mock.calls).toEqual([['ab'], ['a'], ['ab'], ['abc']])
  })

  it('preserves the remaining redo after rapid undo and redo with delayed echoes', async () => {
    await render('a')
    for (const letter of 'bcd') delayedMonaco.type(letter)
    await render('abcd')
    delayedMonaco.undo()
    delayedMonaco.undo()
    delayedMonaco.undo()
    delayedMonaco.redo()
    delayedMonaco.redo()
    for (const echo of ['ab', 'a', 'ab']) await render(echo)
    delayedMonaco.redo()
    expect(delayedMonaco.text).toBe('abcd')
    expect(onChange.mock.lastCall).toEqual(['abcd'])
  })

  it('applies an external value matching an echo skipped by a batched commit', async () => {
    await render('a')
    for (const letter of 'bcd') delayedMonaco.type(letter)
    await render('abc')
    expect(delayedMonaco.text).toBe('abcd')
    await render('ab')
    expect(delayedMonaco.text).toBe('ab')
  })

  it('forces a reset to the same prop value while Monaco has newer text', async () => {
    await render('a')
    delayedMonaco.type('b')
    await render('a', { resetKey: 1 })
    expect(delayedMonaco.text).toBe('a')
    expect(onChange.mock.calls).toEqual([['ab']])
  })

  it('forces a reset matching a pending echo and clamps the selection', async () => {
    await render('a\n')
    delayedMonaco.backspace()
    delayedMonaco.type('\nlong line')
    delayedMonaco.setSelections([{
      selectionStartLineNumber: 1, selectionStartColumn: 1,
      positionLineNumber: 2, positionColumn: 10,
    }])
    await render('a', { resetKey: 1 })
    expect(delayedMonaco.text).toBe('a')
    expect(delayedMonaco.setSelections.mock.lastCall).toEqual([[{
      selectionStartLineNumber: 1, selectionStartColumn: 1,
      positionLineNumber: 1, positionColumn: 2,
    }]])
  })

  it('keeps the latest text through overflow and handles external changes after catch-up', async () => {
    await render('a')
    for (let index = 0; index < 201; index++) delayedMonaco.type('b')
    const latest = delayedMonaco.text
    await render('ab')
    expect(delayedMonaco.text).toBe(latest)
    await render(latest)
    await render('starter')
    expect(delayedMonaco.text).toBe('starter')
  })

  it('applies a prop change before onMount without emitting onChange', async () => {
    delayedMonaco.mountDelay = 20
    await render('old')
    await render('restored')
    expect(delayedMonaco.text).toBe('old')
    await act(() => vi.advanceTimersByTime(20))
    expect(delayedMonaco.text).toBe('restored')
    expect(onChange).not.toHaveBeenCalled()
  })
})

describe('CodeEditor resilience and fallbacks', () => {
  it('falls back to an accessible textarea when Monaco initialization rejects', async () => {
    loaderState.status = 'idle'
    loaderState.ensureMonacoLoaded.mockRejectedValueOnce(new Error('CDN blocked'))

    function Controlled() {
      const [code, setCode] = useState('initial = 1')
      return <CodeEditor ariaLabel="Your code" value={code} onChange={setCode} language="python" wordWrap="off" showKeyboardHelp />
    }

    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<Controlled />) })

    const textarea = container.querySelector('textarea[aria-label="Your code"]') as HTMLTextAreaElement
    expect(textarea).not.toBeNull()
    expect(textarea.value).toBe('initial = 1')
    expect(textarea.getAttribute('wrap')).toBe('off')
    expect(container.textContent).toContain('Using the basic code editor')
    expect(editorProps).toHaveLength(0)

    act(() => root.unmount())
    container.remove()
  })

  it('uses Monaco for touch Python runners, retaining four-space tab stops', async () => {
    mediaState.phone = true
    mediaState.coarse = true
    const root = createRoot(document.createElement('div'))
    await act(async () => root.render(<CodeEditor value="" language="python" monacoOnTouch />))
    expect(editorProps.at(-1)).toMatchObject({
      language: 'csg-python',
      options: {
        tabSize: 4, insertSpaces: true, detectIndentation: false,
        bracketPairColorization: { enabled: true }, cursorWidth: 2,
        quickSuggestions: false, suggestOnTriggerCharacters: false, wordBasedSuggestions: 'off',
        inlineSuggest: { enabled: false }, parameterHints: { enabled: false },
      },
    })
    act(() => root.unmount())
  })

  it('indents Python block headers on a touch newline but leaves paste alone', async () => {
    mediaState.phone = true
    const container = document.createElement('div')
    const root = createRoot(container)
    const onChange = vi.fn()
    await act(async () => root.render(<CodeEditor value="" onChange={onChange} language="python" />))
    const textarea = container.querySelector('textarea')!
    for (const inputType of ['insertLineBreak', 'insertFromPaste']) {
      Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(textarea, '    if ready:\n')
      act(() => { textarea.dispatchEvent(new InputEvent('input', { bubbles: true, inputType })) })
      expect(onChange).toHaveBeenLastCalledWith(inputType === 'insertLineBreak' ? '    if ready:\n        ' : '    if ready:\n')
    }
    act(() => root.unmount())
  })

  it('uses the textarea immediately without loading Monaco on coarse pointer or phone viewports', async () => {
    loaderState.status = 'idle'
    mediaState.coarse = true

    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<CodeEditor ariaLabel="Solution code" value="puts 1" language="ruby" />) })

    expect(container.querySelector('textarea[aria-label="Solution code"]')).not.toBeNull()
    expect(loaderState.ensureMonacoLoaded).not.toHaveBeenCalled()
    expect(container.textContent).not.toContain('Using the basic code editor')

    mediaState.coarse = false
    mediaState.phone = true
    await act(async () => { root.render(<CodeEditor ariaLabel="Solution code" value="puts 2" language="ruby" />) })
    expect(container.querySelector('textarea[aria-label="Solution code"]')).not.toBeNull()
    expect(loaderState.ensureMonacoLoaded).not.toHaveBeenCalled()

    act(() => root.unmount())
    container.remove()
  })

  it('respects readOnly and busy on the fallback textarea', () => {
    loaderState.status = 'failed'
    const readOnlyHtml = renderToStaticMarkup(<CodeEditor ariaLabel="Your code" value="x = 1" readOnly />)
    expect(readOnlyHtml).toContain('readOnly=""')
    const busyHtml = renderToStaticMarkup(<CodeEditor ariaLabel="Your code" value="x = 1" busy />)
    expect(busyHtml).toContain('disabled=""')
  })

  it('supports Tab indentation and Escape focus exit on the fallback textarea', async () => {
    loaderState.status = 'failed'
    const onChange = vi.fn()
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => {
      root.render(
        <>
          <CodeEditor ariaLabel="Your code" value="def f():" onChange={onChange} language="python" showKeyboardHelp />
          <button type="button">After fallback</button>
        </>,
      )
    })

    const textarea = container.querySelector('textarea[aria-label="Your code"]') as HTMLTextAreaElement
    textarea.focus()
    textarea.setSelectionRange(8, 8)
    await act(async () => {
      textarea.dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', bubbles: true, cancelable: true }))
    })
    expect(onChange).toHaveBeenCalledWith('def f():    ')

    const toggle = container.querySelector('button[aria-pressed]') as HTMLButtonElement
    Object.defineProperty(toggle, 'offsetParent', { configurable: true, get: () => document.body })
    await act(async () => {
      textarea.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(toggle)

    act(() => root.unmount())
    container.remove()
  })

  it('catches a synchronous Monaco render failure and falls back to textarea', async () => {
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => undefined)
    throwOnMonaco.active = true
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<CodeEditor ariaLabel="Your code" value="x = 1" language="python" />) })

    expect(container.querySelector('textarea[aria-label="Your code"]')).not.toBeNull()
    expect(container.textContent).toContain('Using the basic code editor')

    act(() => root.unmount())
    container.remove()
    consoleError.mockRestore()
  })

  it('falls back immediately on consecutive mounts after a shared stall timeout without waiting again', async () => {
    loaderState.status = 'failed'

    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => {
      root.render(<CodeEditor ariaLabel="Second editor" value="x = 2" language="python" />)
    })

    expect(container.querySelector('textarea[aria-label="Second editor"]')).not.toBeNull()
    expect(container.textContent).toContain('Using the basic code editor')
    expect(container.textContent).not.toContain('Loading code editor')
    expect(loaderState.ensureMonacoLoaded).not.toHaveBeenCalled()

    act(() => root.unmount())
    container.remove()
  })

  it('defers a change to a fine primary pointer until the textarea loses focus', async () => {
    mediaState.coarse = true
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    const render = () => root.render(<CodeEditor ariaLabel="Your code" value="alpha beta" />)
    await act(render)

    const textarea = container.querySelector('textarea')!
    textarea.focus()
    textarea.setSelectionRange(6, 10)
    mediaState.coarse = false
    await act(render)

    expect(container.querySelector('textarea')).toBe(textarea)
    expect(document.activeElement).toBe(textarea)
    expect(textarea.value.slice(textarea.selectionStart, textarea.selectionEnd)).toBe('beta')

    await act(() => textarea.blur())
    expect(container.querySelector<HTMLTextAreaElement>('[data-fake-monaco]')?.value).toBe('alpha beta')
    act(() => root.unmount())
  })
})

it('preserves Off wrapping while the redesigned lesson uses unwrapped Monaco source', () => {
  renderToStaticMarkup(<CodeEditor value="very_long_python_identifier = 'source'" wordWrap="off" />)
  expect((editorProps[0].options as Record<string, unknown>).wordWrap).toBe('off')
  renderToStaticMarkup(<CodeEditor value="old experience" />)
  expect((editorProps[1].options as Record<string, unknown>).wordWrap).toBe('on')
})
