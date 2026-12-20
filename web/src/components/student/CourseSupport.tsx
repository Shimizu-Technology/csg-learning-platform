import { brand } from '../../lib/brand'
import { mailtoHref } from '../../lib/mailto'
import { TERMS } from '../../lib/glossary'
import { useEffect, useRef, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { api } from '../../lib/api'
import { formatShortDate, formatShortDateTime } from '../../lib/format'
import { helpPeriodText } from '../../lib/helpPeriod'
import { prefillCourseQuestion } from '../../lib/courseQuestion'
import { useAuthContext } from '../../contexts/AuthContext'
import type { LearnerCapabilities } from '../../types/api'
import { AnchorButton, Button } from '../ui/Button'
import { conversationPath } from '../../lib/routes'

export function CourseSupport({ capabilities, cohortId, contextLabel, contextPath, buttonLabel = TERMS.messageInstructor }: {
  capabilities?: LearnerCapabilities; cohortId: number; contextLabel: string; contextPath?: string; buttonLabel?: string
}) {
  const { user } = useAuthContext()
  const navigate = useNavigate()
  const [opening, setOpening] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const currentContext = `${user?.id}:${cohortId}:${contextLabel}:${contextPath}:${JSON.stringify(capabilities)}`
  const contextRef = useRef(currentContext)
  contextRef.current = currentContext
  useEffect(() => { contextRef.current = currentContext; return () => { contextRef.current = '' } }, [currentContext])
  const instructorId = capabilities?.support_instructor_id
  const active = capabilities?.support_mode === 'course_question' && Number.isInteger(instructorId) && instructorId! > 0

  async function openQuestion() {
    if (!active || !user || opening) return
    const context = currentContext
    setOpening(true)
    setError(null)
    try {
      const response = await api.createDirectConversation({ cohort_id: cohortId, user_ids: [instructorId!] })
      if (context !== contextRef.current) return
      if (!response.data || response.fromCache) throw new Error(response.error || 'Could not open your instructor conversation. Try again.')
      const conversation = response.data.direct_conversation
      if (conversation.cohort_id !== cohortId) throw new Error('Could not open a conversation for this course. Try again.')
      if (!prefillCourseQuestion(user.id, conversation.id, contextLabel, contextPath || window.location.href, window.localStorage)) {
        throw new Error(`Could not prepare your question on this device. Please try again or contact ${brand.schoolAbbreviation}.`)
      }
      navigate(conversationPath({ type: 'dm', id: conversation.id }, { cohortId }))
    } catch (failure) {
      if (context === contextRef.current) setError(failure instanceof Error ? failure.message : 'Could not open your instructor conversation. Try again.')
    } finally {
      setOpening(false)
    }
  }

  const period = capabilities?.support_expires_at
    ? capabilities.support_mode === 'course_question'
      ? `You can ask for help until ${formatShortDateTime(capabilities.support_expires_at)}.`
      // Only self-paced help ends at an exact time; other classes keep their date.
      : `${TERMS.helpPeriod} end date: ${(capabilities.live_support === false ? formatShortDateTime : formatShortDate)(capabilities.support_expires_at)}.`
    : helpPeriodText(capabilities)
  if (capabilities?.features?.help_requests === false) return null

  return <div className="space-y-2 text-sm text-ink-secondary">
    {active ? <Button variant="secondary" disabled={opening} onClick={() => void openQuestion()}>{opening ? 'Opening conversation…' : buttonLabel}</Button>
      : !period && <p>Asking an instructor for help isn’t available for this course.</p>}
    {period && <p>{period}</p>}
    {error && <p role="alert" className="text-danger-ink">{error}</p>}
    {!active || error ? <AnchorButton variant="quiet" size="sm" href={mailtoHref(brand.supportEmail, `${brand.productName} account support`)}>{TERMS.contactSchool}</AnchorButton> : null}
  </div>
}
