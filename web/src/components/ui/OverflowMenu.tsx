import { useEffect, useId, useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { Link } from 'react-router-dom'
import { MoreHorizontal } from 'lucide-react'
import { IconButton } from './Button'

export type OverflowMenuItem =
  | { key: string; label: ReactNode; icon?: ReactNode; onSelect: () => void; testId?: string; tone?: 'danger'; disabled?: boolean; title?: string }
  | { key: string; label: ReactNode; icon?: ReactNode; to: string; newTab?: boolean; tone?: 'danger'; title?: string }

/**
 * A ⋯ button that opens a small menu of secondary actions (spec §4.2, §4.6).
 * Arrow keys move between items, Escape or choosing an action closes it and
 * returns focus to the button, and a tap outside closes it. Items can be buttons or real links.
 */
export function OverflowMenu({ label, testId, items, size = 'md', align = 'right', portaled = false, className = '' }: {
  label: string
  testId?: string
  items: OverflowMenuItem[]
  size?: 'sm' | 'md'
  align?: 'left' | 'right'
  /** Render outside overflow-clipped lists. */
  portaled?: boolean
  className?: string
}) {
  const [open, setOpen] = useState(false)
  const [placement, setPlacement] = useState<{ upward: boolean; maxHeight: number | null; left?: number; inset?: number }>({ upward: false, maxHeight: null })
  const buttonRef = useRef<HTMLButtonElement>(null)
  const menuRef = useRef<HTMLDivElement>(null)
  const menuId = useId()

  useLayoutEffect(() => {
    if (!open) {
      setPlacement({ upward: false, maxHeight: null })
      return
    }
    const updatePlacement = () => {
      const triggerEl = buttonRef.current
      const menuEl = menuRef.current
      if (!triggerEl || !menuEl) return
      const trigger = triggerEl.getBoundingClientRect()
      const naturalHeight = portaled
        ? menuEl.scrollHeight + menuEl.offsetHeight - menuEl.clientHeight
        : Math.max(menuEl.scrollHeight, menuEl.getBoundingClientRect().height)
      if (naturalHeight === 0) return

      let clipTop = 0
      const viewportHeight = window.innerHeight
      let clipBottom = viewportHeight
      let ancestor = portaled ? null : triggerEl.parentElement
      while (ancestor && ancestor !== document.documentElement) {
        const overflowY = window.getComputedStyle(ancestor).overflowY
        if (/auto|scroll|hidden|clip/.test(overflowY)) {
          const rect = ancestor.getBoundingClientRect()
          if (rect.height > 0) {
            clipTop = Math.max(clipTop, rect.top)
            clipBottom = Math.min(clipBottom, rect.bottom)
          }
        }
        ancestor = ancestor.parentElement
      }

      const spaceBelow = clipBottom - trigger.bottom - 8
      const spaceAbove = trigger.top - clipTop - 8
      const upward = spaceBelow < naturalHeight && spaceAbove > spaceBelow
      const available = Math.floor(upward ? spaceAbove : spaceBelow)
      const maxHeight = available < naturalHeight ? Math.max(0, available) : null
      const width = menuEl.offsetWidth
      const alignedLeft = align === 'right' ? trigger.right - width : trigger.left
      const left = portaled
        ? Math.max(8, Math.min(alignedLeft, document.documentElement.clientWidth - width - 8))
        : undefined
      const inset = portaled ? (upward ? viewportHeight - trigger.top : trigger.bottom) + 6 : undefined
      setPlacement((current) =>
        current.upward === upward && current.maxHeight === maxHeight && current.left === left && current.inset === inset
          ? current
          : { upward, maxHeight, left, inset },
      )
    }
    updatePlacement()
    window.addEventListener('resize', updatePlacement)
    window.addEventListener('scroll', updatePlacement, true)
    return () => {
      window.removeEventListener('resize', updatePlacement)
      window.removeEventListener('scroll', updatePlacement, true)
    }
  }, [open, items.length, align, portaled])

  useEffect(() => {
    if (!open) return
    const menuItems = () =>
      Array.from(menuRef.current?.querySelectorAll<HTMLElement>('[role="menuitem"]:not([disabled]):not([aria-disabled="true"])') || [])
    const frame = requestAnimationFrame(() => menuItems()[0]?.focus())
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target as Node
      if (menuRef.current?.contains(target) || buttonRef.current?.contains(target)) return
      setOpen(false)
    }
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') {
        event.preventDefault()
        event.stopPropagation()
        setOpen(false)
        buttonRef.current?.focus()
        return
      }
      if (event.key === 'Tab') {
        // Resume native tab order at the trigger when the menu is at the end of the body.
        if (portaled) buttonRef.current?.focus()
        setOpen(false)
        return
      }
      if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return
      const list = menuItems()
      if (!list.length) return
      event.preventDefault()
      const index = list.indexOf(document.activeElement as HTMLElement)
      const next = event.key === 'Home' ? 0
        : event.key === 'End' ? list.length - 1
          : event.key === 'ArrowDown' ? (index + 1) % list.length
            : index < 0 ? list.length - 1 : (index - 1 + list.length) % list.length
      list[next]?.focus()
    }
    document.addEventListener('pointerdown', onPointerDown)
    document.addEventListener('keydown', onKeyDown, true)
    return () => {
      cancelAnimationFrame(frame)
      document.removeEventListener('pointerdown', onPointerDown)
      document.removeEventListener('keydown', onKeyDown, true)
    }
  }, [open, portaled])

  const itemClass = (tone?: 'danger') => `flex min-h-11 w-full items-center gap-3 rounded-lg px-3 text-left text-sm font-medium transition-colors hover:bg-surface-sunken focus-visible:bg-surface-sunken disabled:cursor-not-allowed disabled:opacity-50 disabled:hover:bg-transparent lg:min-h-10 [&_svg]:h-4 [&_svg]:w-4 [&_svg]:shrink-0 ${tone === 'danger' ? 'text-danger-ink' : 'text-ink [&_svg]:text-ink-muted'}`

  const menu = open && (
    <div
      ref={menuRef}
      id={menuId}
      role="menu"
      aria-label={label}
      style={{
        maxHeight: placement.maxHeight ?? undefined,
        left: placement.left,
        [placement.upward ? 'bottom' : 'top']: placement.inset,
      }}
      className={`popover-menu z-50 w-64 overflow-y-auto overscroll-contain rounded-xl border border-line bg-surface-overlay p-1.5 shadow-overlay ${
        placement.upward
          ? align === 'right' ? 'origin-bottom-right' : 'origin-bottom-left'
          : align === 'right' ? 'origin-top-right' : 'origin-top-left'
      } ${
        portaled ? 'fixed max-w-[calc(100%-1rem)]'
          : `absolute max-w-[calc(100vw-1rem)] ${align === 'right' ? 'right-0' : 'left-0'} ${placement.upward ? 'bottom-full mb-1.5' : 'top-full mt-1.5'}`
      }`}
    >
      {items.map((item) => 'to' in item ? (
        <Link key={item.key} role="menuitem" to={item.to} target={item.newTab ? '_blank' : undefined} rel={item.newTab ? 'noopener noreferrer' : undefined} onClick={() => setOpen(false)} className={itemClass(item.tone)}>
          {item.icon}
          <span className="min-w-0 flex-1 truncate">{item.label}</span>
        </Link>
      ) : (
        <button
          key={item.key}
          type="button"
          role="menuitem"
          data-testid={item.testId}
          disabled={item.disabled}
          title={item.title}
          onClick={() => {
            if (item.disabled) return
            setOpen(false)
            // The item is about to unmount: put focus back on the ⋯ button
            // first so keyboard users keep their place. An action that opens
            // a dialog can still move focus into it.
            buttonRef.current?.focus()
            item.onSelect()
          }}
          className={itemClass(item.tone)}
        >
          {item.icon}
          <span className="min-w-0 flex-1 truncate">{item.label}</span>
        </button>
      ))}
    </div>
  )

  return (
    <div className={`relative shrink-0 ${className}`}>
      <IconButton
        ref={buttonRef}
        data-testid={testId}
        label={label}
        size={size}
        aria-haspopup="menu"
        aria-expanded={open}
        aria-controls={open ? menuId : undefined}
        onClick={() => setOpen((current) => !current)}
        className={open ? 'bg-surface-sunken text-ink' : ''}
      >
        <MoreHorizontal className="h-5 w-5" aria-hidden="true" />
      </IconButton>
      {open && (portaled ? createPortal(menu, document.body) : menu)}
    </div>
  )
}
