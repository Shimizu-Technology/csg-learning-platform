// @vitest-environment jsdom
import { act, StrictMode, useLayoutEffect, useState } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { Modal } from './Modal'

/** Mirrors ConfirmContext: the dialog's content is cleared in the same update that closes it. */
function Harness() {
  const [options, setOptions] = useState<{ title: string; body: string } | null>({ title: 'Delete this time?', body: 'Students will no longer see it.' })
  return (
    <>
      <button type="button" id="opener" onClick={() => setOptions({ title: 'Delete this time?', body: 'Students will no longer see it.' })}>Open</button>
      <Modal open={Boolean(options)} onClose={() => setOptions(null)} title={options?.title || 'Confirm action'} subtitle={options?.body}>
        <p>{options?.body || 'nothing'}</p>
      </Modal>
    </>
  )
}

function FocusHarness({ showOpener = true, openExternally = false, openTogether = false, expirePointerDuringLayout }: {
  showOpener?: boolean
  openExternally?: boolean
  openTogether?: boolean
  expirePointerDuringLayout?: () => void
}) {
  const [open, setOpen] = useState(false)
  const [nested, setNested] = useState(false)
  useLayoutEffect(() => {
    if (open) expirePointerDuringLayout?.()
  }, [open, expirePointerDuringLayout])
  return (
    <>
      {showOpener && <button id="focus-opener" onClick={() => {
        setOpen(true)
        if (openTogether) setNested(true)
      }}><span>Open dialog</span></button>}
      <a id="link-opener" href="#dialog" onClick={(event) => {
        event.preventDefault()
        setOpen(true)
      }}>Open from a link</a>
      <button id="unrelated">Unrelated</button>
      <Modal open={open || openExternally} onClose={() => setOpen(false)} title="First"
        footer={<button id="cancel" onClick={() => setOpen(false)}>Cancel</button>}>
        <button id="nested-opener" onClick={() => setNested(true)}>Open nested dialog</button>
      </Modal>
      {nested && <Modal open onClose={() => setNested(false)} title="Nested" />}
    </>
  )
}

function click(element: HTMLElement, detail = 1) {
  act(() => element.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, detail })))
}

function pressKey(element: HTMLElement, key: string) {
  act(() => element.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true })))
}

describe('Modal', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
    vi.useFakeTimers()
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
    document.querySelectorAll('[data-state="closing"]').forEach((node) => node.remove())
    act(() => vi.runOnlyPendingTimers())
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })

  it('animates a frozen copy of the last open frame, never the cleared content', () => {
    act(() => root.render(<Harness />))
    act(() => vi.runOnlyPendingTimers())
    const close = document.querySelector<HTMLButtonElement>('[aria-label="Close Delete this time?"]')!
    act(() => close.click())

    // The live dialog is gone at once, so focus and stacking logic only see real dialogs.
    expect(document.querySelectorAll('[data-app-modal]')).toHaveLength(0)
    const ghost = document.querySelector<HTMLElement>('.app-modal-overlay[data-state="closing"]')!
    expect(ghost).not.toBeNull()
    expect(ghost.textContent).toContain('Delete this time?')
    expect(ghost.textContent).toContain('Students will no longer see it.')
    expect(ghost.textContent).not.toContain('Confirm action')
    expect(ghost.textContent).not.toContain('nothing')
    // Not interactive or announced, and no duplicate ids.
    expect(ghost.getAttribute('aria-hidden')).toBe('true')
    expect(ghost.hasAttribute('inert')).toBe(true)
    expect(ghost.querySelector('[role="dialog"]')).toBeNull()
    expect(ghost.querySelector('[id]')).toBeNull()

    act(() => vi.advanceTimersByTime(400))
    expect(document.querySelector('[data-state="closing"]')).toBeNull()
  })

  it('keeps the scroll position the dialog had when it closed', () => {
    act(() => root.render(<Harness />))
    const body = document.querySelector<HTMLElement>('[data-app-modal] .overflow-y-auto')!
    body.scrollTop = 120
    act(() => document.querySelector<HTMLButtonElement>('[aria-label="Close Delete this time?"]')!.click())
    const ghostBody = document.querySelector<HTMLElement>('[data-state="closing"] .overflow-y-auto')!
    expect(ghostBody.scrollTop).toBe(120)
  })

  it('removes the copy as soon as its own animation ends', () => {
    act(() => root.render(<Harness />))
    act(() => document.querySelector<HTMLButtonElement>('[aria-label="Close Delete this time?"]')!.click())
    const ghost = document.querySelector<HTMLElement>('[data-state="closing"]')!
    // A child's animation ending must not remove it early.
    act(() => ghost.firstElementChild!.dispatchEvent(new Event('animationend', { bubbles: true })))
    expect(ghost.isConnected).toBe(true)
    act(() => ghost.dispatchEvent(new Event('animationend')))
    expect(ghost.isConnected).toBe(false)
  })

  it('returns focus to the opener when it closes', () => {
    act(() => root.render(<Harness />))
    const opener = document.getElementById('opener') as HTMLButtonElement
    act(() => document.querySelector<HTMLButtonElement>('[aria-label="Close Delete this time?"]')!.click())
    act(() => opener.focus())
    act(() => opener.click())
    act(() => vi.runOnlyPendingTimers())
    act(() => document.querySelector<HTMLButtonElement>('[data-app-modal] [aria-label="Close Delete this time?"]')!.click())
    expect(document.activeElement).toBe(opener)
  })

  it.each([
    ['unfocused pointer', 'Escape'],
    ['unfocused pointer', 'Cancel'],
    ['focused pointer', 'Escape'],
    ['keyboard', 'Cancel'],
    ['unfocused link', 'Escape'],
  ])('restores focus after %s activation and %s close', (input, close) => {
    act(() => root.render(<StrictMode><FocusHarness /></StrictMode>))
    const opener = container.querySelector<HTMLElement>(input === 'unfocused link' ? '#link-opener' : '#focus-opener')!
    if (input.startsWith('unfocused')) expect(document.activeElement).toBe(document.body)
    else opener.focus()

    // jsdom doesn't generate the click for Enter. A pointer click is
    // dispatched without moving focus to reproduce WebKit's button behavior.
    if (input === 'keyboard') pressKey(opener, 'Enter')
    click(opener.querySelector('span') ?? opener, input === 'keyboard' ? 0 : 1)
    act(() => vi.runOnlyPendingTimers())
    const closeButton = container.querySelector<HTMLButtonElement>('[aria-label="Close First"]')!
    expect(document.activeElement).toBe(closeButton)

    if (close === 'Escape') pressKey(closeButton, 'Escape')
    else click(container.querySelector<HTMLButtonElement>('#cancel')!)

    expect(container.querySelector('[role="dialog"]')).toBeNull()
    expect(document.activeElement).toBe(opener)
  })

  it('returns from the top dialog to its pointer opener inside the underlying dialog', () => {
    act(() => root.render(<FocusHarness />))
    const opener = container.querySelector<HTMLButtonElement>('#focus-opener')!
    opener.focus()
    click(opener)
    act(() => vi.runOnlyPendingTimers())
    const firstClose = container.querySelector<HTMLButtonElement>('[aria-label="Close First"]')!
    const nestedOpener = container.querySelector<HTMLButtonElement>('#nested-opener')!
    expect(document.activeElement).toBe(firstClose)
    click(nestedOpener)
    act(() => vi.runOnlyPendingTimers())

    pressKey(container.querySelector<HTMLButtonElement>('[aria-label="Close Nested"]')!, 'Escape')
    expect(document.activeElement).toBe(nestedOpener)
    pressKey(nestedOpener, 'Escape')
    expect(document.activeElement).toBe(opener)
  })

  it('does not restore focus out of a remaining dialog when the underlying dialog closes first', () => {
    act(() => root.render(<FocusHarness />))
    click(container.querySelector<HTMLButtonElement>('#focus-opener')!)
    act(() => vi.runOnlyPendingTimers())
    click(container.querySelector<HTMLButtonElement>('#nested-opener')!)
    act(() => vi.runOnlyPendingTimers())
    const nestedClose = container.querySelector<HTMLButtonElement>('[aria-label="Close Nested"]')!
    expect(document.activeElement).toBe(nestedClose)

    click(container.querySelector<HTMLButtonElement>('#cancel')!)
    expect(document.activeElement).toBe(nestedClose)
    pressKey(nestedClose, 'Escape')
    expect(document.activeElement).toBe(document.body)
  })

  it('focuses the remaining dialog when two dialogs open from the same pointer click', () => {
    act(() => root.render(<FocusHarness openTogether />))
    const opener = container.querySelector<HTMLButtonElement>('#focus-opener')!
    click(opener)
    act(() => vi.runOnlyPendingTimers())
    const nestedClose = container.querySelector<HTMLButtonElement>('[aria-label="Close Nested"]')!
    expect(document.activeElement).toBe(nestedClose)

    pressKey(nestedClose, 'Escape')
    const firstClose = container.querySelector<HTMLButtonElement>('[aria-label="Close First"]')!
    expect(document.activeElement).toBe(firstClose)
    pressKey(firstClose, 'Escape')
    expect(document.activeElement).toBe(opener)
  })

  it('does not focus a pointer opener removed while its dialog is open', () => {
    act(() => root.render(<FocusHarness />))
    const opener = container.querySelector<HTMLButtonElement>('#focus-opener')!
    click(opener)
    act(() => vi.runOnlyPendingTimers())
    const focus = vi.spyOn(opener, 'focus')
    act(() => root.render(<FocusHarness showOpener={false} />))
    pressKey(container.querySelector<HTMLButtonElement>('[aria-label="Close First"]')!, 'Escape')
    expect(focus).not.toHaveBeenCalled()
    expect(document.activeElement).toBe(document.body)
  })

  it('does not use an earlier unrelated pointer click for a later programmatic open', () => {
    act(() => root.render(<FocusHarness />))
    const unrelated = container.querySelector<HTMLButtonElement>('#unrelated')!
    click(unrelated)
    act(() => vi.runOnlyPendingTimers())
    act(() => root.render(<FocusHarness openExternally />))
    act(() => vi.runOnlyPendingTimers())
    act(() => root.render(<FocusHarness />))
    expect(document.activeElement).toBe(document.body)
  })

  it('retains the pointer opener if the activation expires before passive effects', () => {
    act(() => root.render(<FocusHarness expirePointerDuringLayout={() => vi.advanceTimersByTime(0)} />))
    const opener = container.querySelector<HTMLButtonElement>('#focus-opener')!
    click(opener)
    act(() => vi.runOnlyPendingTimers())
    pressKey(container.querySelector<HTMLButtonElement>('[aria-label="Close First"]')!, 'Escape')
    expect(document.activeElement).toBe(opener)
  })

  it('discards an unrelated pointer before a non-click keyboard opener', () => {
    act(() => root.render(<FocusHarness />))
    click(container.querySelector<HTMLButtonElement>('#unrelated')!)
    document.addEventListener('keydown', () => root.render(<FocusHarness openExternally />), { once: true })
    pressKey(document.body, 'F2')
    act(() => vi.runOnlyPendingTimers())
    act(() => root.render(<FocusHarness />))
    expect(document.activeElement).toBe(document.body)
  })

  it('drops an unrelated pointer before a later programmatic opener even with timers pending', async () => {
    act(() => root.render(<FocusHarness />))
    click(container.querySelector<HTMLButtonElement>('#unrelated')!)
    await Promise.resolve()
    act(() => root.render(<FocusHarness openExternally />))
    act(() => vi.runOnlyPendingTimers())
    act(() => root.render(<FocusHarness />))
    expect(document.activeElement).toBe(document.body)
  })

  it('ignores a defaultPrevented Escape and closes on a subsequent Escape', () => {
    act(() => root.render(<Harness />))
    const prevented = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })
    prevented.preventDefault()
    act(() => document.dispatchEvent(prevented))
    expect(document.querySelector('[data-app-modal]')).not.toBeNull()

    act(() => document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })))
    expect(document.querySelector('[data-app-modal]')).toBeNull()
  })

  it('combines subtitle and extra describedBy ids on the dialog aria-describedby attribute', () => {
    act(() => root.render(
      <Modal open onClose={() => {}} title="Request account deletion?" subtitle="Primary summary." describedBy="extra-note">
        <p id="extra-note">Extra consequence note.</p>
      </Modal>,
    ))
    const dialog = container.querySelector<HTMLElement>('[role="dialog"]')!
    const ids = dialog.getAttribute('aria-describedby')?.split(/\s+/) ?? []
    expect(ids).toHaveLength(2)
    expect(ids[1]).toBe('extra-note')
    expect(ids.map((id) => document.getElementById(id)?.textContent)).toEqual([
      'Primary summary.',
      'Extra consequence note.',
    ])
  })

  it('supports describedBy without a subtitle and omits aria-describedby when neither is set', () => {
    act(() => root.render(
      <Modal open onClose={() => {}} title="Notice" describedBy="solo-note">
        <p id="solo-note">Only note.</p>
      </Modal>,
    ))
    const dialogWithNote = container.querySelector<HTMLElement>('[role="dialog"]')!
    expect(dialogWithNote.getAttribute('aria-describedby')).toBe('solo-note')

    act(() => root.render(<Modal open onClose={() => {}} title="Bare dialog" />))
    const bareDialog = container.querySelector<HTMLElement>('[role="dialog"]')!
    expect(bareDialog.hasAttribute('aria-describedby')).toBe(false)
  })
})
