// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ConfirmProvider, useConfirm } from './ConfirmContext'

function Trigger({
  options,
  onResult,
}: {
  options: Parameters<ReturnType<typeof useConfirm>>[0]
  onResult: (confirmed: boolean) => void
}) {
  const confirm = useConfirm()
  return (
    <button
      type="button"
      onClick={() => {
        void confirm(options).then(onResult)
      }}
    >
      Open confirm
    </button>
  )
}

describe('ConfirmContext', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
    document.querySelectorAll('[data-state="closing"]').forEach((node) => node.remove())
    vi.unstubAllGlobals()
  })

  it('announces both the description and the deletion review note through aria-describedby', async () => {
    const onResult = vi.fn()
    act(() => root.render(
      <ConfirmProvider>
        <Trigger
          options={{
            title: 'Request account deletion?',
            description: 'This sends a request to Hafa Class support (Shimizu Technology). Your account and class records will not be deleted immediately.',
            note: 'While we review your request, school cohort emails to you stop and your private calendar links are turned off.',
            confirmLabel: 'Send request',
            tone: 'danger',
          }}
          onResult={onResult}
        />
      </ConfirmProvider>,
    ))

    act(() => container.querySelector('button')!.click())
    const dialog = container.querySelector<HTMLElement>('[role="dialog"]')!
    const ids = dialog.getAttribute('aria-describedby')?.split(/\s+/) ?? []
    expect(ids).toHaveLength(2)
    expect(ids.map((id) => document.getElementById(id)?.textContent)).toEqual([
      'This sends a request to Hafa Class support (Shimizu Technology). Your account and class records will not be deleted immediately.',
      'While we review your request, school cohort emails to you stop and your private calendar links are turned off.',
    ])

    const confirmButton = [...dialog.querySelectorAll('button')].find((btn) => btn.textContent?.trim() === 'Send request')!
    await act(async () => {
      confirmButton.click()
      await Promise.resolve()
    })
    expect(onResult).toHaveBeenCalledWith(true)
  })

  it('keeps aria-describedby scoped to the description for confirm callers without a note', async () => {
    const onResult = vi.fn()
    act(() => root.render(
      <ConfirmProvider>
        <Trigger
          options={{
            title: 'Remove item?',
            description: 'This removes the item from your list.',
          }}
          onResult={onResult}
        />
      </ConfirmProvider>,
    ))

    act(() => container.querySelector('button')!.click())
    const dialog = container.querySelector<HTMLElement>('[role="dialog"]')!
    const ids = dialog.getAttribute('aria-describedby')?.split(/\s+/) ?? []
    expect(ids).toHaveLength(1)
    expect(document.getElementById(ids[0])?.textContent).toBe('This removes the item from your list.')

    const cancelButton = [...dialog.querySelectorAll('button')].find((btn) => btn.textContent?.trim() === 'Cancel')!
    await act(async () => {
      cancelButton.click()
      await Promise.resolve()
    })
    expect(onResult).toHaveBeenCalledWith(false)
  })
})
