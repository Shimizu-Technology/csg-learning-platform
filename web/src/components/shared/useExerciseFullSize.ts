import { useLayoutEffect, useRef, useState } from 'react'
import { lockBodyScroll } from '../../lib/bodyScrollLock'

// Keep Monaco mounted so expanding an exercise preserves selection, undo and the run in progress.
export function useExerciseFullSize(editable: boolean) {
  const frame = useRef<HTMLDivElement>(null)
  const toggleRef = useRef<HTMLButtonElement>(null)
  const [expanded, setExpanded] = useState(false)
  // A submitted attempt may close the editor. Reopening it starts inline.
  if (!editable && expanded) setExpanded(false)
  const fullSize = editable && expanded
  useLayoutEffect(() => {
    if (!fullSize || !frame.current) return
    const unlock = lockBodyScroll()
    const siblings: HTMLElement[] = []
    const container = frame.current
    for (let node: HTMLElement = container; node.parentElement; node = node.parentElement) {
      for (const sibling of node.parentElement.children) {
        if (sibling !== node && sibling instanceof HTMLElement && !sibling.inert) {
          siblings.push(sibling)
          sibling.inert = true
        }
      }
    }
    const toggle = toggleRef.current
    toggle?.focus({ preventScroll: true })
    return () => {
      unlock()
      for (const sibling of siblings) sibling.inert = false
    }
  }, [fullSize])
  const toggleFullSize = () => {
    if (fullSize) toggleRef.current?.focus()
    setExpanded(!fullSize)
  }
  return { frame, toggleRef, fullSize, toggleFullSize }
}
