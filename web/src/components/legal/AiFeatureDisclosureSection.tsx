import { useEffect, useState } from 'react'
import { useAuthContext } from '../../contexts/AuthContext'
import { api, type AiPublicDisclosure } from '../../lib/api'
import { aiDisclosureQueryForViewer, aiFeatureLabel, formatDisclosureDate } from '../../lib/legalBrand'

interface AiFeatureDisclosureSectionProps {
  /** Optional override used in tests; when omitted, fetches from GET /api/v1/public/ai_disclosures. */
  disclosures?: AiPublicDisclosure[]
  /** Optional hostname override for signed-out host resolution tests. */
  hostname?: string
}

export function AiFeatureDisclosureSection({ disclosures: providedDisclosures, hostname }: AiFeatureDisclosureSectionProps = {}) {
  const { isLoading, isSignedIn, schoolSlug, user } = useAuthContext()
  const [fetchedDisclosures, setFetchedDisclosures] = useState<AiPublicDisclosure[]>([])

  const query = aiDisclosureQueryForViewer(
    { isLoading, isSignedIn, schoolSlug, user },
    hostname ?? (typeof window !== 'undefined' ? window.location.hostname : ''),
  )

  useEffect(() => {
    if (providedDisclosures !== undefined) return
    if (typeof api.getPublicAiDisclosures !== 'function') return
    if (!query.ready) {
      setFetchedDisclosures([])
      return
    }

    const controller = new AbortController()
    setFetchedDisclosures([])

    api
      .getPublicAiDisclosures({
        authenticated: query.authenticated,
        schoolSlug: query.schoolSlug,
        hostname: query.hostname,
        signal: controller.signal,
      })
      .then((response) => {
        if (controller.signal.aborted) return
        if (!response.error && Array.isArray(response.data?.disclosures)) {
          setFetchedDisclosures(response.data.disclosures)
        } else {
          setFetchedDisclosures([])
        }
      })
      .catch(() => {
        if (!controller.signal.aborted) setFetchedDisclosures([])
      })

    return () => controller.abort()
  }, [providedDisclosures, query.ready, query.authenticated, query.schoolSlug, query.hostname])

  const disclosures = providedDisclosures ?? fetchedDisclosures
  if (disclosures.length === 0) return null

  return (
    <section aria-labelledby="ai-feature-disclosures-heading">
      <h2 id="ai-feature-disclosures-heading">AI-assisted features</h2>
      <div className="not-prose mt-4 space-y-4">
        {disclosures.map((disclosure) => (
          <div
            key={`${disclosure.school_slug}:${disclosure.feature_key}`}
            className="rounded-md border border-brand-line bg-surface-raised p-5 text-sm leading-6 text-ink"
          >
            <div className="flex flex-wrap items-baseline justify-between gap-2">
              <h3 className="text-base font-bold tracking-tight text-ink">
                {aiFeatureLabel(disclosure.feature_key)}
              </h3>
              <p className="text-xs font-semibold tabular-nums text-ink-secondary">
                Policy {disclosure.policy_version} · Effective {formatDisclosureDate(disclosure.effective_on)}
              </p>
            </div>
            <p className="mt-3 whitespace-pre-line text-ink-secondary">
              {disclosure.disclosure_summary}
            </p>
            {disclosure.status === 'retired' && (
              <p className="mt-3 rounded-md border border-brand-line bg-brand-cream px-3 py-2 text-xs text-ink-secondary">
                This feature is retired for this school. This disclosure remains available while previously processed work stays within the applicable retention period.
              </p>
            )}
          </div>
        ))}
      </div>
    </section>
  )
}
