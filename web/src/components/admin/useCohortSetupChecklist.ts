import { useEffect, useState } from 'react'
import { api } from '../../lib/api'
import type { components } from '../../types/api.generated'

export type SetupChecklist = components['schemas']['CohortSetupChecklist']

export function useCohortSetupChecklist(cohortId: number, refreshOnFocus = false) {
  const [setup, setSetup] = useState<SetupChecklist>()
  const [error, setError] = useState<string>()
  const [unavailable, setUnavailable] = useState(false)
  const [attempt, setAttempt] = useState(0)
  const retry = () => setAttempt(value => value + 1)

  useEffect(() => {
    let controller: AbortController
    async function refresh() {
      controller?.abort()
      const request = new AbortController()
      controller = request
      const result = await api.getCohortSetupChecklist(cohortId, request.signal)
      if (request.signal.aborted) return
      setUnavailable(result.status === 404)
      setSetup(result.data ?? undefined)
      setError(result.data ? undefined : result.error ?? 'Could not load cohort setup.')
    }
    void refresh()
    if (refreshOnFocus) window.addEventListener('focus', refresh)
    return () => {
      controller.abort()
      if (refreshOnFocus) window.removeEventListener('focus', refresh)
    }
  }, [cohortId, attempt, refreshOnFocus])

  return { setup, setSetup, error, unavailable, retry }
}
