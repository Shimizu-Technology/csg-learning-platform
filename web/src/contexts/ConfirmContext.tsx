import { createContext, useCallback, useContext, useId, useRef, useState, type ReactNode } from 'react'
import { AlertTriangle, CalendarDays } from 'lucide-react'
import { Modal } from '../components/shared/Modal'
import { Button } from '../components/ui/Button'

interface ConfirmOptions {
  title: string
  description: string
  confirmLabel?: string
  cancelLabel?: string
  tone?: 'default' | 'danger'
  /** 'calendar' is a neutral icon for scheduling confirmations that are not warnings. */
  icon?: 'warning' | 'calendar'
  /** Extra consequence text shown in a highlighted note under the description. */
  note?: string
  confirmationText?: string
  confirmationLabel?: string
}

type ConfirmRequest = (options: ConfirmOptions) => Promise<boolean>

const ConfirmContext = createContext<ConfirmRequest | null>(null)

export function ConfirmProvider({ children }: { children: ReactNode }) {
  const [options, setOptions] = useState<ConfirmOptions | null>(null)
  const [confirmationValue, setConfirmationValue] = useState('')
  const resolverRef = useRef<((confirmed: boolean) => void) | null>(null)
  const noteId = useId()

  const requestConfirm = useCallback<ConfirmRequest>((nextOptions) => {
    resolverRef.current?.(false)
    setConfirmationValue('')
    setOptions(nextOptions)
    return new Promise<boolean>((resolve) => {
      resolverRef.current = resolve
    })
  }, [])

  const finish = (confirmed: boolean) => {
    resolverRef.current?.(confirmed)
    resolverRef.current = null
    setConfirmationValue('')
    setOptions(null)
  }

  return (
    <ConfirmContext.Provider value={requestConfirm}>
      {children}
      <Modal
        open={Boolean(options)}
        onClose={() => finish(false)}
        title={options?.title || 'Confirm action'}
        subtitle={options?.description}
        describedBy={options?.note ? noteId : undefined}
        icon={options?.icon === 'calendar'
          ? <span className="flex h-10 w-10 items-center justify-center rounded-xl bg-surface-sunken text-ink-secondary"><CalendarDays className="h-5 w-5" aria-hidden="true" /></span>
          : <span className={`flex h-10 w-10 items-center justify-center rounded-xl ${options?.tone === 'danger' ? 'bg-danger-soft text-danger-ink' : 'bg-warning-soft text-warning-ink'}`}><AlertTriangle className="h-5 w-5" aria-hidden="true" /></span>}
        size="md"
        footer={
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Button variant="secondary" onClick={() => finish(false)}>{options?.cancelLabel || 'Cancel'}</Button>
            <Button
              variant={options?.tone === 'danger' ? 'danger' : 'primary'}
              disabled={Boolean(options?.confirmationText) && confirmationValue.trim().toLowerCase() !== options?.confirmationText?.trim().toLowerCase()}
              onClick={() => finish(true)}
            >
              {options?.confirmLabel || 'Continue'}
            </Button>
          </div>
        }
      >
        {options?.note && (
          <p id={noteId} className="rounded-xl border border-warning-line bg-warning-soft px-3 py-2 text-sm leading-6 text-warning-ink">{options.note}</p>
        )}
        {options?.confirmationText && (
          <label className="block">
            <span className="mb-2 block text-sm font-semibold text-ink-secondary">
              {options.confirmationLabel || 'Type the confirmation text to continue'}
            </span>
            <input
              autoFocus
              autoComplete="off"
              spellCheck={false}
              value={confirmationValue}
              onChange={(event) => setConfirmationValue(event.target.value)}
              className="min-h-11 w-full rounded-xl border border-line-strong bg-surface-raised px-3 text-sm text-ink outline-none transition-[border-color,box-shadow] focus:border-focus focus:ring-2 focus:ring-focus/25"
            />
          </label>
        )}
      </Modal>
    </ConfirmContext.Provider>
  )
}

export function useConfirm() {
  const context = useContext(ConfirmContext)
  if (!context) throw new Error('useConfirm must be used within ConfirmProvider')
  return context
}
