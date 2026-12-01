// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { OverflowMenu } from './OverflowMenu'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

let root: Root
let container: HTMLDivElement

beforeEach(() => {
  window.requestAnimationFrame = ((callback: FrameRequestCallback) => window.setTimeout(() => callback(performance.now()), 0)) as typeof window.requestAnimationFrame
  window.cancelAnimationFrame = ((id: number) => window.clearTimeout(id)) as typeof window.cancelAnimationFrame
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
})

afterEach(async () => {
  await act(async () => root.unmount())
  container.remove()
})

const tick = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 5)) })
const key = (target: Element, name: string) => act(async () => {
  target.dispatchEvent(new KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true }))
})

it('returns focus to the ⋯ button before running a keyboard-chosen action', async () => {
  let focusedDuringSelect: Element | null = null
  const onSelect = vi.fn(() => { focusedDuringSelect = document.activeElement })
  await act(async () => root.render(
    <MemoryRouter>
      <OverflowMenu label="Conversation options" items={[
        { key: 'mute', label: 'Mute', onSelect: vi.fn() },
        { key: 'copy', label: 'Copy link', onSelect },
      ]} />
    </MemoryRouter>,
  ))
  const trigger = container.querySelector<HTMLButtonElement>('[aria-label="Conversation options"]')!
  trigger.focus()
  await act(async () => trigger.click())
  await tick()
  const items = () => Array.from(container.querySelectorAll<HTMLButtonElement>('[role="menuitem"]'))
  expect(document.activeElement).toBe(items()[0])

  await key(document.activeElement!, 'ArrowDown')
  expect(document.activeElement?.textContent).toBe('Copy link')
  // Enter on a focused button activates it.
  await act(async () => (document.activeElement as HTMLButtonElement).click())

  expect(onSelect).toHaveBeenCalledTimes(1)
  expect(focusedDuringSelect).toBe(trigger)
  expect(container.querySelector('[role="menu"]')).toBeNull()
  expect(document.activeElement).toBe(trigger)
})

it('lets an action move focus on, such as into a dialog it opens', async () => {
  const dialogButton = document.createElement('button')
  document.body.appendChild(dialogButton)
  await act(async () => root.render(
    <MemoryRouter>
      <OverflowMenu label="Options" items={[{ key: 'open', label: 'Open dialog', onSelect: () => dialogButton.focus() }]} />
    </MemoryRouter>,
  ))
  const trigger = container.querySelector<HTMLButtonElement>('[aria-label="Options"]')!
  await act(async () => trigger.click())
  await tick()
  await act(async () => container.querySelector<HTMLButtonElement>('[role="menuitem"]')!.click())
  expect(document.activeElement).toBe(dialogButton)
  dialogButton.remove()
})

it('flips the menu upward when there is not enough room below the trigger', async () => {
  Object.defineProperty(window, 'innerHeight', { configurable: true, value: 600 })
  await act(async () => root.render(
    <MemoryRouter>
      <OverflowMenu label="Row options" items={[
        { key: 'edit', label: 'Edit', onSelect: vi.fn() },
        { key: 'delete', label: 'Delete', onSelect: vi.fn() },
      ]} />
    </MemoryRouter>,
  ))
  const trigger = container.querySelector<HTMLButtonElement>('[aria-label="Row options"]')!
  vi.spyOn(trigger, 'getBoundingClientRect').mockReturnValue({
    top: 520, bottom: 560, left: 200, right: 244, width: 44, height: 40, x: 200, y: 520, toJSON: () => ({}),
  })
  const origRect = HTMLElement.prototype.getBoundingClientRect
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    if (this.getAttribute('role') === 'menu') {
      return { top: 566, bottom: 726, left: 40, right: 244, width: 204, height: 160, x: 40, y: 566, toJSON: () => ({}) }
    }
    return origRect.call(this)
  })

  await act(async () => trigger.click())
  const menu = container.querySelector<HTMLElement>('[role="menu"]')!
  expect(menu.className).toContain('bottom-full')
  expect(menu.className).not.toContain('top-full')
  vi.restoreAllMocks()
})

it('uses clipping ancestor bounds and caps menu height when neither side fits', async () => {
  Object.defineProperty(window, 'innerHeight', { configurable: true, value: 900 })
  await act(async () => root.render(
    <MemoryRouter>
      <div data-testid="clip-box" style={{ overflowY: 'hidden' }}>
        <OverflowMenu label="Clipped options" items={[
          { key: 'a', label: 'A', onSelect: vi.fn() },
          { key: 'b', label: 'B', onSelect: vi.fn() },
        ]} />
      </div>
    </MemoryRouter>,
  ))
  const clipBox = container.querySelector<HTMLElement>('[data-testid="clip-box"]')!
  const trigger = container.querySelector<HTMLButtonElement>('[aria-label="Clipped options"]')!
  vi.spyOn(clipBox, 'getBoundingClientRect').mockReturnValue({
    top: 100, bottom: 260, left: 0, right: 400, width: 400, height: 160, x: 0, y: 100, toJSON: () => ({}),
  })
  vi.spyOn(trigger, 'getBoundingClientRect').mockReturnValue({
    top: 210, bottom: 250, left: 200, right: 244, width: 44, height: 40, x: 200, y: 210, toJSON: () => ({}),
  })
  const origRect = HTMLElement.prototype.getBoundingClientRect
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    if (this.getAttribute('role') === 'menu') {
      return { top: 256, bottom: 456, left: 40, right: 244, width: 204, height: 200, x: 40, y: 256, toJSON: () => ({}) }
    }
    return origRect.call(this)
  })

  await act(async () => trigger.click())
  const menu = container.querySelector<HTMLElement>('[role="menu"]')!
  expect(menu.className).toContain('bottom-full')
  expect(menu.className).toContain('overflow-y-auto')
  expect(menu.style.maxHeight).toBe('102px')
  vi.restoreAllMocks()
})

it('caps menu height strictly inside tight clipping bounds even below 88px', async () => {
  Object.defineProperty(window, 'innerHeight', { configurable: true, value: 900 })
  await act(async () => root.render(
    <MemoryRouter>
      <div data-testid="tight-clip" style={{ overflowY: 'hidden' }}>
        <OverflowMenu label="Tight options" items={[
          { key: 'a', label: 'A', onSelect: vi.fn() },
          { key: 'b', label: 'B', onSelect: vi.fn() },
        ]} />
      </div>
    </MemoryRouter>,
  ))
  const clipBox = container.querySelector<HTMLElement>('[data-testid="tight-clip"]')!
  const trigger = container.querySelector<HTMLButtonElement>('[aria-label="Tight options"]')!
  vi.spyOn(clipBox, 'getBoundingClientRect').mockReturnValue({
    top: 100, bottom: 230, left: 0, right: 400, width: 400, height: 130, x: 0, y: 100, toJSON: () => ({}),
  })
  vi.spyOn(trigger, 'getBoundingClientRect').mockReturnValue({
    top: 168, bottom: 208, left: 200, right: 244, width: 44, height: 40, x: 200, y: 168, toJSON: () => ({}),
  })
  const origRect = HTMLElement.prototype.getBoundingClientRect
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    if (this.getAttribute('role') === 'menu') {
      return { top: 214, bottom: 414, left: 40, right: 244, width: 204, height: 200, x: 40, y: 214, toJSON: () => ({}) }
    }
    return origRect.call(this)
  })

  await act(async () => trigger.click())
  const menu = container.querySelector<HTMLElement>('[role="menu"]')!
  expect(menu.className).toContain('bottom-full')
  expect(menu.style.maxHeight).toBe('60px')
  vi.restoreAllMocks()
})

it('skips disabled items during initial focus and keyboard navigation while guarding activation', async () => {
  const onDisabled = vi.fn()
  const onEnabled = vi.fn()
  await act(async () => root.render(
    <MemoryRouter>
      <OverflowMenu label="Lesson options" items={[
        { key: 'publish', label: 'Publish', onSelect: onDisabled, disabled: true },
        { key: 'preview', label: 'Preview', onSelect: onEnabled },
        { key: 'delete', label: 'Delete', onSelect: onDisabled, disabled: true, tone: 'danger' },
        { key: 'copy', label: 'Copy link', onSelect: onEnabled },
        { key: 'archive', label: 'Archive', onSelect: onDisabled, disabled: true },
      ]} />
    </MemoryRouter>,
  ))

  const trigger = container.querySelector<HTMLButtonElement>('[aria-label="Lesson options"]')!
  await act(async () => trigger.click())
  await tick()

  // Initial focus skips the disabled first item and lands on Preview.
  expect(document.activeElement?.textContent).toBe('Preview')

  // ArrowDown skips disabled Delete and lands on Copy link.
  await key(document.activeElement!, 'ArrowDown')
  expect(document.activeElement?.textContent).toBe('Copy link')

  // ArrowDown wraps past disabled Archive and Publish back to Preview.
  await key(document.activeElement!, 'ArrowDown')
  expect(document.activeElement?.textContent).toBe('Preview')

  // ArrowUp wraps to the last enabled item (Copy link).
  await key(document.activeElement!, 'ArrowUp')
  expect(document.activeElement?.textContent).toBe('Copy link')

  // Home and End target the first and last enabled items only.
  await key(document.activeElement!, 'Home')
  expect(document.activeElement?.textContent).toBe('Preview')
  await key(document.activeElement!, 'End')
  expect(document.activeElement?.textContent).toBe('Copy link')

  // Disabled items remain non-activatable.
  const publishBtn = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="menuitem"]'))
    .find((el) => el.textContent === 'Publish')!
  expect(publishBtn.disabled).toBe(true)
  await act(async () => publishBtn.click())
  expect(onDisabled).not.toHaveBeenCalled()
})
