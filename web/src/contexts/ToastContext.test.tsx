// @vitest-environment jsdom
import { act, useEffect } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ToastProvider, useToast } from './ToastContext'

const handle: { toast?: ReturnType<typeof useToast> } = {}
function Grab() {
  const value = useToast()
  useEffect(() => {
    handle.toast = value
  }, [value])
  return null
}

describe('toasts', () => {
  beforeEach(() => vi.useFakeTimers())
  afterEach(() => {
    vi.unstubAllGlobals()
    vi.useRealTimers()
  })

  it('shows an identical message once and keeps it up for the full time again', () => {
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    act(() => root.render(<ToastProvider><Grab /></ToastProvider>))
    act(() => { handle.toast!.success('Saved'); handle.toast!.success('Saved') })
    expect(container.querySelectorAll('[role="status"]')).toHaveLength(1)
    act(() => vi.advanceTimersByTime(3000))
    act(() => handle.toast!.success('Saved'))
    act(() => vi.advanceTimersByTime(3000))
    expect(container.querySelectorAll('[role="status"]')).toHaveLength(1)
    act(() => vi.advanceTimersByTime(2000))
    expect(container.querySelectorAll('[role="status"]')).toHaveLength(0)
    // Different messages and types still stack.
    act(() => { handle.toast!.success('Saved'); handle.toast!.error('Saved'); handle.toast!.success('Published') })
    expect(container.querySelectorAll('[role="status"], [role="alert"]')).toHaveLength(3)
    act(() => root.unmount())
    container.remove()
  })

  it('keeps default success and error toasts top-anchored at every breakpoint with live roles and dismiss', () => {
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    act(() => root.render(<ToastProvider><Grab /></ToastProvider>))
    act(() => {
      handle.toast!.success('Draft saved')
      handle.toast!.error('Could not approve these submissions.')
    })

    const status = container.querySelector('[role="status"]')
    const alert = container.querySelector('[role="alert"]')
    expect(status?.textContent).toContain('Draft saved')
    expect(alert?.textContent).toContain('Could not approve these submissions.')
    expect(status?.className).toContain('app-toast')
    expect(status?.className).not.toContain('app-toast-above-nav')
    expect(alert?.className).toContain('app-toast')
    expect(alert?.className).not.toContain('app-toast-above-nav')

    const region = status?.parentElement
    expect(region).toBe(alert?.parentElement)
    expect(region?.className).toContain('right-4')
    expect(region?.className).toContain('top-4')
    expect(region?.className).toContain('sm:right-6')
    expect(region?.className).toContain('sm:top-6')
    expect(region?.className).toContain('flex-col')
    expect(region?.className).not.toContain('bottom-[')

    const dismissButton = alert?.querySelector<HTMLButtonElement>('button[aria-label="Dismiss notification"]')
    act(() => { dismissButton?.click() })
    expect(container.querySelector('[role="alert"]')).toBeNull()
    expect(container.querySelector('[role="status"]')).not.toBeNull()

    act(() => root.unmount())
    container.remove()
  })

  it('stacks scheduled and ordinary toasts together on desktop in arrival order', () => {
    vi.stubGlobal('matchMedia', (query: string) => ({
      matches: query === '(min-width: 64rem)',
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
    }))
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    act(() => root.render(<ToastProvider><Grab /></ToastProvider>))

    try {
      act(() => {
        handle.toast!.success('Update scheduled', { mobilePlacement: 'above-nav' })
        handle.toast!.error('Could not approve these submissions.')
      })

      const status = container.querySelector('[role="status"]')
      const alert = container.querySelector('[role="alert"]')
      expect(status?.parentElement).toBe(alert?.parentElement)
      expect(Array.from(status?.parentElement?.children ?? [])).toEqual([status, alert])
      expect(status?.parentElement?.className).toContain('sm:top-6')
    } finally {
      act(() => root.unmount())
      container.remove()
    }
  })

  it('anchors opt-in above-nav toasts above the mobile bottom bar below lg without moving ordinary toasts', () => {
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    act(() => root.render(<ToastProvider><Grab /></ToastProvider>))
    act(() => {
      handle.toast!.success('Update scheduled', { mobilePlacement: 'above-nav' })
      handle.toast!.error('Could not approve these submissions.')
    })

    const status = container.querySelector('[role="status"]')
    const alert = container.querySelector('[role="alert"]')
    expect(status?.textContent).toContain('Update scheduled')
    expect(status?.className).toContain('app-toast')
    expect(status?.className).toContain('app-toast-above-nav')

    const aboveNavRegion = status?.parentElement
    const defaultRegion = alert?.parentElement
    expect(aboveNavRegion).not.toBe(defaultRegion)
    expect(aboveNavRegion?.className).toContain('bottom-[calc(5rem+env(safe-area-inset-bottom,0px))]')
    expect(aboveNavRegion?.className).toContain('flex-col-reverse')
    expect(aboveNavRegion?.className).not.toContain('top-4')

    expect(defaultRegion?.className).toContain('right-4')
    expect(defaultRegion?.className).toContain('top-4')
    expect(defaultRegion?.className).toContain('sm:right-6')
    expect(defaultRegion?.className).toContain('sm:top-6')
    expect(defaultRegion?.className).not.toContain('bottom-[')

    // Deduplication and timeout still apply to opt-in toasts.
    act(() => { handle.toast!.success('Update scheduled', { mobilePlacement: 'above-nav' }) })
    expect(container.querySelectorAll('[role="status"]')).toHaveLength(1)
    act(() => vi.advanceTimersByTime(4500))
    expect(container.querySelectorAll('[role="status"]')).toHaveLength(0)

    act(() => root.unmount())
    container.remove()
  })
})
