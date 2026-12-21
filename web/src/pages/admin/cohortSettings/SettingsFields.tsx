import { useState } from 'react'
import { AlertTriangle, Github } from 'lucide-react'
import { Link } from 'react-router-dom'
import { CourseOfferingSettings } from '../../../components/admin/CourseOfferingSettings'
import { DeliveryChoice } from './DeliveryChoice'
import { ReviewResponseSettings } from '../../../components/admin/ReviewResponseSettings'
import { GuidedTermsFields } from './GuidedTermsFields'
import { ReviewTargetField } from '../../../components/admin/ReviewTargetField'
import { FeatureSettings } from '../../../components/admin/FeatureSettings'
import { SegmentButton, SegmentedControl } from '../../../components/ui/Choice'
import { cohortPath } from '../../../lib/routes'
import { schoolDateInputValue } from '../../../lib/schoolTime'
import { COHORT_STATUS_OPTIONS, DEFAULT_PACE_WEEKS } from './settingsForm'
import type { CohortSettingsController } from './useCohortSettings'

export function SettingsFields({ settings }: { settings: CohortSettingsController }) {
  const {
    user,
    setOfferingDraft,
    cohort,
    saving,
    setReviewResponseDraft,
    savedReviewResponse,
    setFeatureDraft,
    setAttendanceDraft,
    editNextStep,
    setEditNextStep,
    savedRevision,
    editCourseDelivery,
    setEditCourseDelivery,
    guidedTerms,
    setGuidedTerms,
    reviewTarget,
    setReviewTarget,
    editPaceWeeks,
    setEditPaceWeeks,
    editPaceEnabled,
    setEditPaceEnabled,
    editStartDate,
    setEditStartDate,
    editEndDate,
    setEditEndDate,
    editGithubOrganization,
    setEditGithubOrganization,
    editStatus,
    chooseStatus,
  } = settings
  const [effectiveFeatures, setEffectiveFeatures] = useState<Record<string, boolean> | null>(null)
  const learningPlansOff = effectiveFeatures
    ? effectiveFeatures.learning_plans === false
    : cohort.features?.learning_plans === false
  const canMarkUpcoming = editStartDate > schoolDateInputValue(new Date())
  return (
    <>
      <div className="app-surface space-y-4 p-5">
        <Link to={cohortPath(cohort.id)} className="app-link inline-flex min-h-11 items-center">
          Back to {cohort.name}
        </Link>
        <h2 className="text-lg font-bold">Cohort settings</h2>
        <div id="cohort-status">
          <SegmentedControl label="Cohort status" className="max-sm:flex max-sm:flex-col">
            {COHORT_STATUS_OPTIONS.map((option) => (
              <SegmentButton
                key={option.value}
                disabled={option.value === 'upcoming' && !canMarkUpcoming}
                selected={editStatus === option.value}
                onClick={() => void chooseStatus(option.value)}
                className={option.value === 'archived' ? 'text-danger-ink' : undefined}
              >
                {option.value === 'upcoming' && !canMarkUpcoming
                  ? 'Upcoming (move start date)'
                  : option.label}
              </SegmentButton>
            ))}
          </SegmentedControl>
          <p className="mt-2 text-sm text-ink-secondary">
            {COHORT_STATUS_OPTIONS.find((option) => option.value === editStatus)?.description}
          </p>
        </div>
        <div id="cohort-dates" className="grid gap-4 sm:grid-cols-2">
          <label className="block min-w-0 text-sm font-semibold">
            Cohort start date
            <input
              aria-label="Cohort start date"
              type="date"
              className="app-control mt-1 block w-full"
              value={editStartDate}
              onChange={(e) => setEditStartDate(e.target.value)}
            />
            <span className="mt-1 block text-xs font-normal leading-5 text-ink-secondary">
              Controls when this cohort becomes active and serves as the fallback start date for modules without their own start date.
            </span>
          </label>
          <label className="block min-w-0 text-sm font-semibold">
            Cohort end date <span className="font-normal text-ink-muted">(optional)</span>
            <input
              aria-label="Cohort end date"
              type="date"
              className="app-control mt-1 block w-full"
              value={editEndDate}
              min={editStartDate || undefined}
              onChange={(e) => setEditEndDate(e.target.value)}
            />
            <span className="mt-1 block text-xs font-normal leading-5 text-ink-secondary">
              Reference finish date shown on cohort cards. It does not lock lessons or cut off student access on its own.
            </span>
          </label>
        </div>
        <section className="space-y-3 border-t border-line pt-4" aria-labelledby="course-access-heading">
          <h2 id="course-access-heading" className="text-base font-semibold text-ink">
            Course access for new enrollments
          </h2>
          <DeliveryChoice value={editCourseDelivery} onChange={setEditCourseDelivery} />
          {editCourseDelivery === 'guided' && <GuidedTermsFields terms={guidedTerms} onChange={setGuidedTerms} />}
        </section>
        {user?.role === 'admin' && (
          <ReviewResponseSettings
            key={`review-${cohort.id}-${savedRevision}`}
            cohortId={cohort.id}
            onDraftChange={setReviewResponseDraft}
            savedResponse={savedReviewResponse}
          >
            <ReviewTargetField value={reviewTarget} onChange={setReviewTarget} />
          </ReviewResponseSettings>
        )}
        {user?.role === 'admin' && (
          <FeatureSettings
            key={`features-${cohort.id}-${savedRevision}`}
            cohortId={cohort.id}
            courseDelivery={editCourseDelivery}
            onDraftChange={setFeatureDraft}
            onAttendanceDraftChange={setAttendanceDraft}
            onEffectiveChange={setEffectiveFeatures}
            showReviewResponse={false}
          />
        )}
        {user?.role === 'admin' && (editCourseDelivery === 'self_paced' || editCourseDelivery === 'guided') && cohort.cohort_type !== 'alumni' && (
          <CourseOfferingSettings
            onSalesChange={settings.updateSales}
            offeringDirty={saving || Boolean(Object.keys(settings.offeringDraft).length) || editCourseDelivery !== cohort.course_delivery}
            reviewChanged={Boolean(settings.reviewResponseDraft)}
            key={`${cohort.id}-${savedRevision}`}
            cohort={cohort}
            courseDelivery={editCourseDelivery}
            onSaved={async () => {}}
            onDraftChange={setOfferingDraft}
          />
        )}
        {user?.role === 'admin' && <section className="app-surface space-y-4 p-5" aria-labelledby="next-step-heading">
          <h2 id="next-step-heading" className="text-lg font-bold text-ink">Next step after completion</h2>
          <p className="text-sm text-ink-secondary">
            Optional. With certificates on, learners see this card after they complete the course. Choose one destination.
          </p>
          <label className="block text-sm font-semibold">Title
            <input className="app-control mt-1 block w-full" value={editNextStep.title} maxLength={120}
              onChange={(event) => setEditNextStep({ ...editNextStep, title: event.target.value })} />
          </label>
          <label className="block text-sm font-semibold">Description
            <textarea className="app-control mt-1 block w-full" rows={3} value={editNextStep.description} maxLength={500}
              onChange={(event) => setEditNextStep({ ...editNextStep, description: event.target.value })} />
          </label>
          <div className="grid gap-4 sm:grid-cols-2">
            <label className="block min-w-0 text-sm font-semibold">Destination URL
              <input type="url" className="app-control mt-1 block w-full" value={editNextStep.url} maxLength={2048} placeholder="https://…"
                onChange={(event) => setEditNextStep({ ...editNextStep, url: event.target.value })} />
            </label>
            <label className="block min-w-0 text-sm font-semibold">Course offering slug
              <input className="app-control mt-1 block w-full" value={editNextStep.offering_slug} maxLength={120} placeholder="python-foundations"
                onChange={(event) => setEditNextStep({ ...editNextStep, offering_slug: event.target.value })} />
            </label>
          </div>
        </section>}
        {editCourseDelivery !== 'program' && cohort.cohort_type !== 'alumni' && (
          <section className="mt-4 border-t border-line pt-4" aria-labelledby="learner-pace-heading">
            <h2 id="learner-pace-heading" className="text-base font-semibold text-ink">
              Learner-chosen pace
            </h2>
            <p className="mt-1 text-xs text-ink-secondary">
              Each learner gets their own start date (the cohort start, or the day they first open the course if
              later). {editCourseDelivery === 'guided' ? 'Every lesson opens on that date instead of the class calendar. ' : ''}
              Learners pick a pace, which sets a soft target each week and one firm final-project date. Uses learning
              plans, so the Learning plans feature must stay on.
            </p>
            <label className="mt-3 flex min-h-11 items-center gap-3 text-sm font-semibold text-ink">
              <input
                type="checkbox"
                checked={editPaceEnabled}
                onChange={(e) => {
                  setEditPaceEnabled(e.target.checked)
                  if (e.target.checked && !editPaceWeeks.trim()) setEditPaceWeeks(DEFAULT_PACE_WEEKS)
                }}
                disabled={saving}
                className="h-5 w-5"
              />
              Let learners choose their pace
            </label>
            {editPaceEnabled && learningPlansOff && (
              <p
                role="alert"
                className="mt-2 flex items-start gap-2 rounded-xl border border-warning-line bg-warning-soft px-3 py-2 text-xs leading-5 text-warning-ink"
              >
                <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
                <span>
                  <strong>Learning plans is currently Off for this cohort.</strong> Turn Learning plans On in Features
                  above before saving, or learners will not see the pace picker.
                </span>
              </p>
            )}
            {editPaceEnabled && (
              <label className="mt-2 block max-w-xs text-xs font-semibold text-ink-secondary">
                Pace choices, in weeks
                <input
                  type="text"
                  inputMode="numeric"
                  value={editPaceWeeks}
                  onChange={(e) => setEditPaceWeeks(e.target.value)}
                  disabled={saving}
                  aria-describedby="learner-pace-help"
                  className="app-control mt-1 w-full"
                />
                <span id="learner-pace-help" className="mt-1 block font-normal text-ink-muted">
                  Up to four choices from 1 to 26, separated by commas.
                </span>
              </label>
            )}
          </section>
        )}
        <div className="mt-4 border-t border-line pt-4">
          <label
            htmlFor="cohort-github-organization"
            className="flex items-center gap-1.5 text-base font-semibold text-ink"
          >
            <Github className="h-4 w-4" /> GitHub organization
          </label>
          <p className="mt-1 text-xs text-ink-secondary">
            Used to check student membership and invitations. Add the organization name from its GitHub URL; resource
            links are managed separately.
          </p>
          <div className="mt-3 flex flex-col gap-2 sm:flex-row sm:items-center">
            <input
              id="cohort-github-organization"
              type="text"
              autoCapitalize="none"
              autoCorrect="off"
              spellCheck={false}
              value={editGithubOrganization}
              onChange={(e) => setEditGithubOrganization(e.target.value)}
              disabled={saving}
              placeholder="e.g. your-school-github-org"
              className="app-control w-full max-w-md"
            />
          </div>
        </div>
      </div>
    </>
  )
}
