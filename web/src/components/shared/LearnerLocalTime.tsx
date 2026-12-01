import { useEffect, useState } from 'react'
import { learnerLocalTime } from '../../lib/schoolTime'

// Keep the learner's clock current while the staff member stays on this screen.
export function LearnerLocalTime({ name, zone, inline }: { name: string; zone?: string | null; inline?: boolean }) {
  const [, setMinute] = useState(0)
  useEffect(() => {
    if (!zone) return
    const interval = window.setInterval(() => setMinute((minute) => minute + 1), 60_000)
    return () => window.clearInterval(interval)
  }, [zone])
  const text = learnerLocalTime(name, zone)
  const Element = inline ? 'span' : 'p'
  return text ? <Element className="text-xs text-ink-secondary">{inline ? `· ${text}` : text}</Element> : null
}
