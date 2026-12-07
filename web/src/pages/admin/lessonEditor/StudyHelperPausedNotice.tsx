import { CirclePause } from 'lucide-react'
import { studyHelperPausedMessage, type StudyHelperCheck, type StudyHelperSetting } from './studyHelperSetting'

/*
 * Says when the hint helper is paused on a saved Hints on block: it has no
 * passing block check yet, or its answer or a Stuck? box changed since the
 * last one. Hidden while the draft moves the block off Hints on.
 */
export function StudyHelperPausedNotice({ setting, check, className = '' }: {
  setting: StudyHelperSetting
  check?: StudyHelperCheck | null
  className?: string
}) {
  const message = setting === 'hints_on' ? studyHelperPausedMessage(check) : null
  if (!message) return null

  return (
    <p className={`flex items-start gap-1.5 text-xs font-semibold leading-5 text-warning-ink ${className}`} data-study-helper-paused="">
      <CirclePause className="mt-0.5 h-3.5 w-3.5 shrink-0" aria-hidden="true" />
      {message}
    </p>
  )
}
