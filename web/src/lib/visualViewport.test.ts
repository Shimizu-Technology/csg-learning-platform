// @vitest-environment jsdom

import { act, createElement } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  KEYBOARD_THRESHOLD_PX,
  isEditableElement,
  measureViewport,
  useKeyboardAwareViewport,
} from './visualViewport'

describe('isEditableElement', () => {
  afterEach(() => {
    document.body.innerHTML = ''
  })

  it('recognizes text inputs, textarea, select, contenteditable, and markdown/Monaco editors', () => {
    const textInput = document.createElement('input')
    textInput.type = 'text'
    const untypedInput = document.createElement('input')
    const textarea = document.createElement('textarea')
    const select = document.createElement('select')
    const editable = document.createElement('div')
    editable.setAttribute('contenteditable', 'true')
    const editableChild = document.createElement('p')
    editable.appendChild(editableChild)
    const mdSurface = document.createElement('div')
    mdSurface.className = 'md-editor-surface'
    mdSurface.setAttribute('role', 'textbox')
    const monaco = document.createElement('div')
    monaco.className = 'monaco-editor'
    const monacoLines = document.createElement('div')
    monaco.appendChild(monacoLines)
    document.body.append(textInput, untypedInput, textarea, select, editable, mdSurface, monaco)

    expect(isEditableElement(textInput)).toBe(true)
    expect(isEditableElement(untypedInput)).toBe(true)
    expect(isEditableElement(textarea)).toBe(true)
    expect(isEditableElement(select)).toBe(true)
    expect(isEditableElement(editable)).toBe(true)
    expect(isEditableElement(editableChild)).toBe(true)
    expect(isEditableElement(mdSurface)).toBe(true)
    expect(isEditableElement(monacoLines)).toBe(true)
  })

  it('rejects buttons, checkboxes, radios, non-editable contenteditable=false, and null', () => {
    const button = document.createElement('button')
    const inputButton = document.createElement('input')
    inputButton.type = 'button'
    const submitInput = document.createElement('input')
    submitInput.type = 'submit'
    const checkbox = document.createElement('input')
    checkbox.type = 'checkbox'
    const radio = document.createElement('input')
    radio.type = 'radio'
    const nonEditable = document.createElement('div')
    nonEditable.setAttribute('contenteditable', 'false')
    const disabledTextarea = document.createElement('textarea')
    disabledTextarea.disabled = true
    document.body.append(button, inputButton, submitInput, checkbox, radio, nonEditable, disabledTextarea)

    expect(isEditableElement(null)).toBe(false)
    expect(isEditableElement(document.body)).toBe(false)
    expect(isEditableElement(button)).toBe(false)
    expect(isEditableElement(inputButton)).toBe(false)
    expect(isEditableElement(submitInput)).toBe(false)
    expect(isEditableElement(checkbox)).toBe(false)
    expect(isEditableElement(radio)).toBe(false)
    expect(isEditableElement(nonEditable)).toBe(false)
    expect(isEditableElement(disabledTextarea)).toBe(false)
  })
})

describe('measureViewport', () => {
  it('reports no keyboard when the visual viewport fills the layout viewport', () => {
    expect(measureViewport(844, { height: 844, offsetTop: 0, scale: 1 })).toEqual({
      height: 844,
      top: 0,
      keyboardInset: 0,
      keyboardOpen: false,
    })
  })

  it('reads the on-screen keyboard as the space below the panned visual viewport when unzoomed and editable', () => {
    expect(measureViewport(844, { height: 508, offsetTop: 40, scale: 1 }, { editableFocused: true })).toEqual({
      height: 508,
      top: 40,
      keyboardInset: 296,
      keyboardOpen: true,
    })
  })

  it('ignores small changes such as a collapsing toolbar', () => {
    expect(measureViewport(844, { height: 844 - KEYBOARD_THRESHOLD_PX, offsetTop: 0, scale: 1 }).keyboardOpen).toBe(false)
  })

  it('does not treat pinch zoom as an open keyboard even with a large height gap', () => {
    expect(measureViewport(844, { height: 422, offsetTop: 0, scale: 2 }, { editableFocused: true })).toEqual({
      height: 422,
      top: 0,
      keyboardInset: 0,
      keyboardOpen: false,
    })
    expect(measureViewport(844, { height: 508, offsetTop: 0, scale: 1.02 }, { editableFocused: true }).keyboardOpen).toBe(false)
    expect(measureViewport(844, { height: 508, offsetTop: 0, scale: 1.005 }, { editableFocused: true }).keyboardOpen).toBe(true)
  })

  it('does not treat a viewport height gap as an open keyboard when no editable control has focus', () => {
    expect(measureViewport(844, { height: 508, offsetTop: 0, scale: 1 }, { editableFocused: false })).toEqual({
      height: 508,
      top: 0,
      keyboardInset: 0,
      keyboardOpen: false,
    })
  })
})

describe('useKeyboardAwareViewport', () => {
  let root: Root | null = null
  let container: HTMLDivElement | null = null
  const original = Object.getOwnPropertyDescriptor(window, 'visualViewport')

  afterEach(() => {
    act(() => root?.unmount())
    container?.remove()
    root = null
    if (original) Object.defineProperty(window, 'visualViewport', original)
    else delete (window as { visualViewport?: unknown }).visualViewport
    vi.restoreAllMocks()
  })

  function mountProbe() {
    const viewport = Object.assign(new EventTarget(), {
      height: window.innerHeight,
      offsetTop: 0,
      scale: 1,
    })
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: viewport })
    vi.spyOn(window, 'requestAnimationFrame').mockImplementation((callback) => {
      callback(0)
      return 1
    })
    function Probe() {
      useKeyboardAwareViewport(true)
      return createElement(
        'div',
        null,
        createElement('textarea', { 'aria-label': 'Overall feedback' }),
        createElement('button', { type: 'button' }, 'A'),
      )
    }
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
    act(() => root?.render(createElement(Probe)))
    const textarea = container.querySelector<HTMLTextAreaElement>('textarea')!
    const gradeButton = container.querySelector<HTMLButtonElement>('button')!
    return { viewport, textarea, gradeButton }
  }

  it('publishes the visible height for a normal keyboard with an editable textarea focused and cleans up on close and unmount', () => {
    const { viewport, textarea } = mountProbe()
    expect(document.documentElement.dataset.keyboard).toBeUndefined()

    act(() => textarea.focus())
    viewport.height = window.innerHeight - 300
    viewport.scale = 1
    act(() => viewport.dispatchEvent(new Event('resize')))
    expect(document.documentElement.dataset.keyboard).toBe('open')
    expect(document.documentElement.style.getPropertyValue('--visual-viewport-height')).toBe(`${window.innerHeight - 300}px`)
    expect(document.documentElement.style.getPropertyValue('--keyboard-inset')).toBe('300px')

    viewport.height = window.innerHeight
    act(() => viewport.dispatchEvent(new Event('resize')))
    expect(document.documentElement.dataset.keyboard).toBeUndefined()
    expect(document.documentElement.style.getPropertyValue('--visual-viewport-height')).toBe('')

    viewport.height = window.innerHeight - 300
    act(() => viewport.dispatchEvent(new Event('resize')))
    expect(document.documentElement.dataset.keyboard).toBe('open')
    act(() => root?.unmount())
    root = null
    expect(document.documentElement.dataset.keyboard).toBeUndefined()
  })

  it('does not treat 2x pinch zoom with focus on a grade button as an open keyboard', () => {
    const { viewport, gradeButton } = mountProbe()
    act(() => gradeButton.focus())
    viewport.height = Math.round(window.innerHeight / 2)
    viewport.scale = 2
    act(() => viewport.dispatchEvent(new Event('resize')))
    expect(document.documentElement.dataset.keyboard).toBeUndefined()
    expect(document.documentElement.style.getPropertyValue('--keyboard-inset')).toBe('')
  })

  it('does not treat 2x pinch zoom with focus in the feedback textarea as an open keyboard', () => {
    const { viewport, textarea } = mountProbe()
    act(() => textarea.focus())
    viewport.height = Math.round(window.innerHeight / 2)
    viewport.scale = 2
    act(() => viewport.dispatchEvent(new Event('resize')))
    expect(document.documentElement.dataset.keyboard).toBeUndefined()
    expect(document.documentElement.style.getPropertyValue('--keyboard-inset')).toBe('')
  })

  it('clears the open keyboard state when focus moves from the textarea to a non-editable button', () => {
    const { viewport, textarea, gradeButton } = mountProbe()
    act(() => textarea.focus())
    viewport.height = window.innerHeight - 300
    viewport.scale = 1
    act(() => viewport.dispatchEvent(new Event('resize')))
    expect(document.documentElement.dataset.keyboard).toBe('open')

    act(() => gradeButton.focus())
    expect(document.documentElement.dataset.keyboard).toBeUndefined()
    expect(document.documentElement.style.getPropertyValue('--keyboard-inset')).toBe('')
  })
})
