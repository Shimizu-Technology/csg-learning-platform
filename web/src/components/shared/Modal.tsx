import { useCallback, useEffect, useId, useLayoutEffect, useRef } from 'react'
import { X } from 'lucide-react'
import { lockBodyScroll } from '../../lib/bodyScrollLock'
import { IconButton } from '../ui/Button'

interface ModalProps {
  open: boolean
  onClose: () => void
  title: string
  subtitle?: string
  describedBy?: string
  icon?: React.ReactNode
  children?: React.ReactNode
  footer?: React.ReactNode
  size?: 'md' | 'lg' | 'xl'
  fixedHeight?: boolean
  variant?: 'modal' | 'drawer'
}

const FOCUSABLE_SELECTOR = 'button:not([disabled]), a[href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])'
const MODAL_SELECTOR = '[data-app-modal]'

interface PointerActivation {
  event: MouseEvent
  opener: HTMLElement
  focused: Element | null
}

let pointerActivation: PointerActivation | null = null

function expirePointerActivation(activation: PointerActivation) {
  if (pointerActivation === activation) pointerActivation = null
}

// Listen before React handles the click, including for modals mounted by that
// click. WebKit may leave focus where it was when a pointer activates a button.
if (typeof document !== 'undefined') {
  const clearPointerActivation = () => { pointerActivation = null }
  document.addEventListener('keydown', clearPointerActivation, true)
  document.addEventListener('pointerdown', clearPointerActivation, true)
  document.addEventListener('click', (event) => {
    pointerActivation = null
    if (event.detail === 0 || event.button !== 0 || !(event.target instanceof Element)) return

    const opener = event.target.closest(`${FOCUSABLE_SELECTOR}, summary`)
    if (!(opener instanceof HTMLElement) || opener.matches(':disabled') || opener.closest('[inert]')) return

    const topDialog = Array.from(document.querySelectorAll(MODAL_SELECTOR)).at(-1)
    if (topDialog && !topDialog.contains(opener)) return

    const activation = { event, opener, focused: document.activeElement }
    pointerActivation = activation
    // Fallback if the click never reaches the document's bubble listener.
    window.setTimeout(() => expirePointerActivation(activation), 0)
  }, true)
  document.addEventListener('click', (event) => {
    const activation = pointerActivation
    if (activation?.event !== event) return
    // React has handled the discrete click by this point. Let its opening
    // commit capture focus first, then discard the candidate.
    queueMicrotask(() => expirePointerActivation(activation))
  })
}

/** Longest exit animation plus a margin; the ghost is removed by then even if animationend never fires. */
const EXIT_FALLBACK_MS = 320

/**
 * Plays the close animation on a static copy of the dialog's last open frame.
 * Callers usually clear the state a dialog renders from as they close it
 * (ConfirmContext drops its title, forms reset), so animating the live tree
 * could flash a blank or different dialog. The copy can't re-render: it is
 * inert, hidden from assistive technology, ignores pointers, carries no ids,
 * and removes itself when the animation ends.
 */
export function playModalExit(overlay: HTMLElement) {
  if (typeof document === 'undefined' || !overlay.firstChild) return
  const ghost = overlay.cloneNode(true) as HTMLElement
  ghost.setAttribute('data-state', 'closing')
  ghost.setAttribute('aria-hidden', 'true')
  ghost.setAttribute('inert', '')
  ghost.removeAttribute('id')
  ghost.querySelectorAll('[id]').forEach((node) => node.removeAttribute('id'))
  ghost.querySelectorAll('[data-app-modal], [role="dialog"]').forEach((node) => {
    node.removeAttribute('data-app-modal')
    node.removeAttribute('role')
    node.removeAttribute('aria-modal')
  })
  document.body.appendChild(ghost)
  // cloneNode doesn't copy scroll positions; restore them so a scrolled
  // dialog leaves showing what the person was looking at.
  const sources = [overlay, ...Array.from(overlay.querySelectorAll<HTMLElement>('*'))]
  const copies = [ghost, ...Array.from(ghost.querySelectorAll<HTMLElement>('*'))]
  sources.forEach((source, index) => {
    if (!source.scrollTop && !source.scrollLeft) return
    const copy = copies[index]
    if (!copy) return
    copy.scrollTop = source.scrollTop
    copy.scrollLeft = source.scrollLeft
  })
  const modalWindow = window
  let removed = false
  const remove = () => {
    if (removed) return
    removed = true
    modalWindow.clearTimeout(timer)
    ghost.remove()
  }
  const timer = modalWindow.setTimeout(remove, EXIT_FALLBACK_MS)
  ghost.addEventListener('animationend', (event) => {
    if (event.target === ghost) remove()
  })
}

const sizeMap = {
  md: 'max-w-lg',
  lg: 'max-w-2xl',
  xl: 'max-w-4xl',
}

export function Modal({ open, onClose, title, subtitle, describedBy, icon, children, footer, size = 'lg', fixedHeight = false, variant = 'modal' }: ModalProps) {
  const overlayRef = useRef<HTMLDivElement | null>(null)
  // When the dialog leaves the DOM (closed or unmounted), animate a copy of its last frame out.
  const setOverlay = useCallback((node: HTMLDivElement | null) => {
    overlayRef.current = node
    if (!node) return
    return () => {
      overlayRef.current = null
      playModalExit(node)
    }
  }, [])
  const dialogRef = useRef<HTMLDivElement>(null)
  const openingFocus = useRef<{ dialog: HTMLDivElement | null; focusedAtOpen: Element | null; opener: HTMLElement | null } | null>(null)
  const onCloseRef = useRef(onClose)
  const titleId = useId()
  const subtitleId = useId()

  useEffect(() => {
    onCloseRef.current = onClose
  }, [onClose])

  useLayoutEffect(() => {
    if (!open) {
      openingFocus.current = null
      return
    }

    const dialog = dialogRef.current
    const focusedAtOpen = document.activeElement
    const pointerOpener = pointerActivation && (
      focusedAtOpen === pointerActivation.focused ||
      focusedAtOpen === document.body ||
      dialog?.contains(focusedAtOpen)
    ) ? pointerActivation.opener : null
    const opener = pointerOpener ?? (focusedAtOpen instanceof HTMLElement ? focusedAtOpen : null)
    // The pointer candidate can expire before passive effects are flushed.
    openingFocus.current = { dialog, focusedAtOpen, opener }
  }, [open])

  useEffect(() => {
    if (!open || !openingFocus.current) return

    const { dialog, focusedAtOpen, opener } = openingFocus.current
    const releaseScrollLock = lockBodyScroll()
    const handleEsc = (e: KeyboardEvent) => {
      const openDialogs = Array.from(document.querySelectorAll<HTMLElement>(MODAL_SELECTOR))
      if (openDialogs.at(-1) !== dialogRef.current) return

      if (e.key === 'Escape' && !e.defaultPrevented) onCloseRef.current()
      if (e.key !== 'Tab' || !dialogRef.current) return

      const focusable = Array.from(dialogRef.current.querySelectorAll<HTMLElement>(FOCUSABLE_SELECTOR))
      if (focusable.length === 0) {
        e.preventDefault()
        dialogRef.current.focus()
        return
      }

      const first = focusable[0]
      const last = focusable[focusable.length - 1]
      if (!dialogRef.current.contains(document.activeElement)) {
        e.preventDefault()
        ;(e.shiftKey ? last : first).focus()
      } else if (e.shiftKey && document.activeElement === first) {
        e.preventDefault()
        last.focus()
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault()
        first.focus()
      }
    }

    const handleFocusIn = (e: FocusEvent) => {
      const currentDialog = dialogRef.current
      if (!currentDialog || !(e.target instanceof Node) || currentDialog.contains(e.target)) return

      const openDialogs = Array.from(document.querySelectorAll<HTMLElement>(MODAL_SELECTOR))
      if (openDialogs.at(-1) !== currentDialog) return

      const firstFocusable = currentDialog.querySelector<HTMLElement>(FOCUSABLE_SELECTOR)
      ;(firstFocusable || currentDialog).focus()
    }
    document.addEventListener('keydown', handleEsc)
    document.addEventListener('focusin', handleFocusIn)

    const focusFrame = requestAnimationFrame(() => {
      const currentDialog = dialogRef.current
      if (!currentDialog) return
      const openDialogs = Array.from(document.querySelectorAll<HTMLElement>(MODAL_SELECTOR))
      if (openDialogs.at(-1) !== currentDialog) return
      if (currentDialog.contains(document.activeElement)) return
      const firstFocusable = currentDialog.querySelector<HTMLElement>(FOCUSABLE_SELECTOR)
      ;(firstFocusable || currentDialog).focus()
    })

    return () => {
      cancelAnimationFrame(focusFrame)
      document.removeEventListener('keydown', handleEsc)
      document.removeEventListener('focusin', handleFocusIn)
      releaseScrollLock()
      const focused = document.activeElement
      if (focused !== document.body && focused !== focusedAtOpen && !dialog?.contains(focused)) return

      const remainingTop = Array.from(document.querySelectorAll<HTMLElement>(MODAL_SELECTOR))
        .filter((el) => el !== dialog).at(-1)
      if (opener?.isConnected && opener !== document.body && opener !== document.documentElement &&
        !opener.matches(':disabled') && !opener.closest('[inert], [hidden]') &&
        !dialog?.contains(opener) && (!remainingTop || remainingTop.contains(opener))) {
        opener.focus()
      }
      if (remainingTop && document.activeElement === document.body) {
        const firstFocusable = remainingTop.querySelector<HTMLElement>(FOCUSABLE_SELECTOR)
        ;(firstFocusable || remainingTop).focus()
      }
    }
  }, [open])

  if (!open) return null

  const describedByIds = [subtitle ? subtitleId : null, describedBy?.trim() || null].filter(Boolean).join(' ') || undefined

  return (
    <div
      ref={setOverlay}
      data-state="open"
      className={variant === 'drawer' ? 'app-modal-overlay fixed inset-0 z-50 flex justify-end bg-scrim' : 'app-modal-overlay fixed inset-0 z-50 flex items-end justify-center overflow-y-auto overscroll-contain bg-scrim p-0 sm:items-start sm:p-4 sm:pt-[8vh]'}
      onClick={(e) => {
        if (e.target === overlayRef.current) onClose()
      }}
    >
      <div
        ref={dialogRef}
        data-app-modal
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        aria-describedby={describedByIds}
        tabIndex={-1}
        className={variant === 'drawer' ? `lesson-outline-drawer flex h-dvh w-full max-w-md flex-col overflow-hidden bg-surface-overlay shadow-overlay outline-none` : `app-modal flex w-full flex-col ${sizeMap[size]} max-h-[92dvh] overflow-hidden rounded-t-3xl bg-surface-overlay pb-[env(safe-area-inset-bottom,0px)] shadow-overlay outline-none sm:max-h-[84dvh] sm:rounded-2xl sm:pb-0`}
      >
        <div className="flex shrink-0 items-start justify-between gap-4 border-b border-line px-5 py-4 sm:px-6">
          <div className="flex items-center gap-3 min-w-0">
            {icon}
            <div className="min-w-0">
              <h2 id={titleId} className="text-lg font-bold tracking-tight text-ink">{title}</h2>
              {subtitle && <p id={subtitleId} className="mt-0.5 text-sm leading-5 text-ink-muted">{subtitle}</p>}
            </div>
          </div>
          <IconButton label={`Close ${title}`} onClick={onClose} className="-mr-2 -mt-1">
            <X className="h-5 w-5" />
          </IconButton>
        </div>

        {children && (
          <div className={`min-h-0 overflow-y-auto px-5 py-4 sm:px-6 ${variant === 'drawer' ? 'flex-1 pb-[calc(1rem+env(safe-area-inset-bottom,0px))]' : fixedHeight ? 'h-[70dvh] flex flex-col sm:h-[64vh]' : 'max-h-[68dvh] sm:max-h-[60vh]'}`}>
            {children}
          </div>
        )}

        {footer && (
          <div className="shrink-0 border-t border-line px-5 py-4 sm:px-6">
            {footer}
          </div>
        )}
      </div>
    </div>
  )
}
