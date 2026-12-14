import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from 'react'
import { AlertCircle, CheckCircle2, X } from 'lucide-react'
import { IconButton } from '../components/ui/Button'
import { useMediaQuery } from '../lib/useMediaQuery'

type ToastType = 'success' | 'error'
export type ToastMobilePlacement = 'default' | 'above-nav'

export interface ToastOptions {
  mobilePlacement?: ToastMobilePlacement
}

interface Toast {
  id: number
  type: ToastType
  message: string
  mobilePlacement: ToastMobilePlacement
}

interface ToastContextValue {
  success: (message: string, options?: ToastOptions) => void
  error: (message: string, options?: ToastOptions) => void
}

const ToastContext = createContext<ToastContextValue | null>(null)

export function ToastProvider({ children }: { children: React.ReactNode }) {
  const [toasts, setToasts] = useState<Toast[]>([])
  const isDesktop = useMediaQuery('(min-width: 64rem)')
  const timeoutIds = useRef(new Map<number, number>())
  // Mirrors `toasts` synchronously so two calls in one tick still de-duplicate.
  const toastsRef = useRef<Toast[]>([])

  const dismiss = useCallback((id: number) => {
    const timeoutId = timeoutIds.current.get(id)
    if (timeoutId) window.clearTimeout(timeoutId)
    timeoutIds.current.delete(id)
    toastsRef.current = toastsRef.current.filter((toast) => toast.id !== id)
    setToasts((current) => current.filter((toast) => toast.id !== id))
  }, [])

  const show = useCallback((type: ToastType, message: string, options?: ToastOptions) => {
    const mobilePlacement: ToastMobilePlacement = options?.mobilePlacement ?? 'default'
    // The same message twice (a double tap, a retry, two listeners) shows once
    // and stays up for the full time again instead of stacking a duplicate.
    const existing = toastsRef.current.find((toast) => toast.type === type && toast.message === message)
    if (existing) {
      const previous = timeoutIds.current.get(existing.id)
      if (previous) window.clearTimeout(previous)
      timeoutIds.current.set(existing.id, window.setTimeout(() => dismiss(existing.id), 4500))
      if (existing.mobilePlacement !== mobilePlacement) {
        toastsRef.current = toastsRef.current.map((toast) =>
          toast.id === existing.id ? { ...toast, mobilePlacement } : toast,
        )
        setToasts((current) =>
          current.map((toast) => (toast.id === existing.id ? { ...toast, mobilePlacement } : toast)),
        )
      }
      return
    }
    const id = Date.now() + Math.random()
    const toast: Toast = { id, type, message, mobilePlacement }
    toastsRef.current = [...toastsRef.current, toast]
    setToasts((current) => [...current, toast])
    timeoutIds.current.set(id, window.setTimeout(() => dismiss(id), 4500))
  }, [dismiss])

  useEffect(() => () => {
    timeoutIds.current.forEach((timeoutId) => window.clearTimeout(timeoutId))
    timeoutIds.current.clear()
  }, [])

  const value = useMemo<ToastContextValue>(() => ({
    success: (message: string, options?: ToastOptions) => show('success', message, options),
    error: (message: string, options?: ToastOptions) => show('error', message, options),
  }), [show])

  // Desktop keeps all notices in arrival order in one top-right stack.
  const topToasts = isDesktop ? toasts : toasts.filter((toast) => toast.mobilePlacement === 'default')
  const aboveNavToasts = isDesktop ? [] : toasts.filter((toast) => toast.mobilePlacement === 'above-nav')

  const renderToast = (toast: Toast) => {
    const isSuccess = toast.type === 'success'
    const Icon = isSuccess ? CheckCircle2 : AlertCircle
    const isAboveNav = toast.mobilePlacement === 'above-nav'
    return (
      <div
        key={toast.id}
        className={`app-toast ${isAboveNav ? 'app-toast-above-nav ' : ''}pointer-events-auto flex items-start gap-3 rounded-xl border bg-surface-raised py-1.5 pl-4 pr-1.5 text-sm shadow-overlay ${
          isSuccess ? 'border-success-line text-success-ink' : 'border-danger-line text-danger-ink'
        }`}
        role={isSuccess ? 'status' : 'alert'}
      >
        <Icon className={`mt-3 h-4 w-4 shrink-0 ${isSuccess ? 'text-success-ink' : 'text-danger-ink'}`} aria-hidden="true" />
        <p className="min-w-0 flex-1 py-2.5 leading-5">{toast.message}</p>
        <IconButton label="Dismiss notification" size="sm" onClick={() => dismiss(toast.id)}>
          <X className="h-4 w-4" aria-hidden="true" />
        </IconButton>
      </div>
    )
  }

  return (
    <ToastContext.Provider value={value}>
      {children}
      <div className="pointer-events-none fixed right-4 top-4 z-[100] flex w-[calc(100vw-2rem)] max-w-sm flex-col gap-3 sm:right-6 sm:top-6">
        {topToasts.map(renderToast)}
      </div>
      {aboveNavToasts.length > 0 && (
        <div className="pointer-events-none fixed inset-x-4 bottom-[calc(5rem+env(safe-area-inset-bottom,0px))] z-[100] mx-auto flex w-auto max-w-sm flex-col-reverse gap-3">
          {aboveNavToasts.map(renderToast)}
        </div>
      )}
    </ToastContext.Provider>
  )
}

export function useToast() {
  const context = useContext(ToastContext)
  if (!context) throw new Error('useToast must be used inside ToastProvider')
  return context
}
