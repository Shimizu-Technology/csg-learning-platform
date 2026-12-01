import { createContext, useContext, type ReactNode } from 'react'

export const LessonVideoPlacementContext = createContext<((id: string) => ReactNode) | null>(null)

export function LessonVideoPlacement({ id }: { id: string }) {
  const render = useContext(LessonVideoPlacementContext)
  return render?.(id)
}
