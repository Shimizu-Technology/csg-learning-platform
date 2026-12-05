// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api } from '../../lib/api'

vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({
    user: { id: 1, full_name: 'Admin User', role: 'admin', is_staff: true, is_admin: true },
    isSignedIn: true,
    isLoading: false,
    enrollments: [],
  }),
}))
import { CohortSetupChecklist } from './CohortSetupChecklist'
import { CohortSetupDateSettings } from './CohortSetupDateSettings'
import type { CohortDetail } from '../../types/api'
import { FEATURE_SWITCH_GROUPS, FEATURE_SWITCH_META, FeatureSettings, resolveEffectiveSwitchState } from './FeatureSettings'
import { GithubSyncHealthPanel } from './GithubSyncHealthPanel'
import { SchoolIdentityPreview } from './SchoolIdentityPreview'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

let container: HTMLDivElement
let root: Root

beforeEach(() => {
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
})

afterEach(async () => {
  await act(async () => root.unmount())
  container.remove()
  vi.restoreAllMocks()
})

const flush = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 10)) })

describe('UX Wave D admin ops components', () => {
  it('defines plain-English labels and descriptions for every grouped switch and computes effective badges', () => {
    expect(FEATURE_SWITCH_GROUPS.flatMap((group) => group.keys).sort()).toEqual(Object.keys(FEATURE_SWITCH_META).sort())
    for (const [key, meta] of Object.entries(FEATURE_SWITCH_META)) {
      expect(meta.label.length).toBeGreaterThan(2)
      expect(meta.label).not.toContain('_')
      expect(meta.description.length).toBeGreaterThan(20)
      expect(key.length).toBeGreaterThan(0)
    }

    expect(resolveEffectiveSwitchState({ key: 'github_app', cohortId: 1, value: true, schoolDefault: false }))
      .toMatchObject({ label: 'Needs school switch', effectiveOn: false })
    expect(resolveEffectiveSwitchState({ key: 'github_app', cohortId: 1, value: null, schoolDefault: true }))
      .toMatchObject({ label: 'Off', extraBadge: { label: 'Cohort opt-in' }, effectiveOn: false })
    expect(resolveEffectiveSwitchState({ key: 'recordings', cohortId: 1, value: null, schoolDefault: true }))
      .toMatchObject({ label: 'On', effectiveOn: true })
  })

  it('renders FeatureSettings with effective badges and View changes link', async () => {
    vi.spyOn(api, 'getFeatureSettings').mockResolvedValue({
      data: {
        features: { recordings: true, github_app: false },
        defaults: { recordings: true, github_app: false },
        overrides: { github_app: true },
        cohort: { id: 9, name: 'Cohort 9' },
        public_catalog_mode: 'automatic',
        review_response_time: 'usually reviewed within 2 business days',
      },
      error: null,
    })

    await act(async () => {
      root.render(
        <MemoryRouter>
          <FeatureSettings cohortId={9} />
        </MemoryRouter>,
      )
    })
    await flush()

    expect(container.textContent).toContain('Needs school switch')
    expect(container.textContent).toContain('View changes')
    expect(container.querySelector('a[href="/admin/settings?tab=changes&cohort_id=9"]')).not.toBeNull()
  })

  it('renders GithubSyncHealthPanel with plain-English learner reasons and student links', async () => {
    vi.spyOn(api, 'getCohortGithubSyncHealth').mockResolvedValue({
      data: {
        cohort_id: 5,
        app_configured: true,
        oauth_configured: true,
        school_github_app_enabled: true,
        cohort_github_app_enabled: true,
        github_sync_enabled: true,
        webhooks_enabled: true,
        reconciliation_enabled: true,
        grade_suggestions_enabled: false,
        installations: [
          {
            id: 1,
            cohort_id: 5,
            app_id: 1001,
            installation_id: 9001,
            account_id: 5001,
            account_login: 'school-org',
            account_type: 'Organization',
            repository_selection: 'selected',
            permissions: { contents: 'read' },
            connection_state: 'connected',
            failure_reason: null,
            connected_at: '2026-11-20T00:00:00Z',
            checked_at: '2026-11-24T00:00:00Z',
          },
        ],
        github_modules: [{ id: 12, name: 'Prework', repository_name: 'prework' }],
        summary: {
          total_learners: 2,
          healthy_count: 1,
          sync_error_count: 1,
          unverified_count: 0,
          not_bound_count: 0,
          identity_missing_count: 0,
          app_not_ready_count: 0,
        },
        learners: [
          {
            enrollment_id: 101,
            user_id: 201,
            full_name: 'Maya Lin',
            email: 'maya@example.com',
            github_username: 'mayalin',
            identity_verified: true,
            github_verified_login: 'mayalin',
            github_verified_at: '2026-11-20T00:00:00Z',
            status: 'sync_error',
            plain_reason: 'The linked GitHub repository could not be found.',
            last_synced_at: '2026-11-24T08:00:00Z',
            next_retry_at: '2026-11-24T09:00:00Z',
            last_error: '404 Not Found',
            bindings: [
              {
                id: 301,
                enrollment_id: 101,
                curriculum_module_id: 12,
                module_name: 'Prework',
                full_name: 'mayalin/prework',
                verification_state: 'verified',
                failure_reason: null,
                verified_at: '2026-11-20T00:00:00Z',
                last_reconciled_at: '2026-11-24T08:00:00Z',
                last_status: 'failed',
                last_error: '404 Not Found',
                next_reconcile_at: '2026-11-24T09:00:00Z',
              },
            ],
          },
        ],
      },
      error: null,
    })

    await act(async () => {
      root.render(
        <MemoryRouter>
          <GithubSyncHealthPanel cohortId={5} />
        </MemoryRouter>,
      )
    })
    await flush()

    expect(container.textContent).toContain('GitHub sync health')
    expect(container.textContent).toContain('Maya Lin')
    expect(container.textContent).toContain('The linked GitHub repository could not be found.')
    expect(container.querySelector('a[href*="/students/201"]')).not.toBeNull()
  })

  it('shows Verified (manual sync) instead of Syncing when automatic sync is off, and flags unbound required modules', async () => {
    vi.spyOn(api, 'getCohortGithubSyncHealth').mockResolvedValue({
      data: {
        cohort_id: 5,
        app_configured: true,
        oauth_configured: true,
        school_github_app_enabled: true,
        cohort_github_app_enabled: true,
        github_sync_enabled: true,
        webhooks_enabled: false,
        reconciliation_enabled: false,
        grade_suggestions_enabled: false,
        installations: [
          {
            id: 1,
            cohort_id: 5,
            app_id: 1001,
            installation_id: 9001,
            account_id: 5001,
            account_login: 'school-org',
            account_type: 'Organization',
            repository_selection: 'selected',
            permissions: { contents: 'read' },
            connection_state: 'connected',
            failure_reason: null,
            connected_at: '2026-11-20T00:00:00Z',
            checked_at: '2026-11-24T00:00:00Z',
          },
        ],
        github_modules: [
          { id: 12, name: 'Prework', repository_name: 'prework' },
          { id: 13, name: 'Capstone', repository_name: 'capstone' },
        ],
        summary: {
          total_learners: 2,
          healthy_count: 1,
          sync_error_count: 0,
          unverified_count: 0,
          not_bound_count: 1,
          identity_missing_count: 0,
          app_not_ready_count: 0,
        },
        learners: [
          {
            enrollment_id: 101,
            user_id: 201,
            full_name: 'Maya Lin',
            email: 'maya@example.com',
            github_username: 'mayalin',
            identity_verified: true,
            github_verified_login: 'mayalin',
            github_verified_at: '2026-11-20T00:00:00Z',
            status: 'healthy',
            plain_reason: 'Repository verified for manual sync. Turn on GitHub webhooks or hourly reconciliation for automatic syncing.',
            last_synced_at: null,
            next_retry_at: null,
            last_error: null,
            bindings: [],
          },
          {
            enrollment_id: 102,
            user_id: 202,
            full_name: 'Leo Cruz',
            email: 'leo@example.com',
            github_username: 'leocruz',
            identity_verified: true,
            github_verified_login: 'leocruz',
            github_verified_at: '2026-11-20T00:00:00Z',
            status: 'not_bound',
            plain_reason: 'No repository is linked for Capstone.',
            last_synced_at: null,
            next_retry_at: null,
            last_error: null,
            bindings: [],
          },
        ],
      },
      error: null,
    })

    await act(async () => {
      root.render(
        <MemoryRouter>
          <GithubSyncHealthPanel cohortId={5} />
        </MemoryRouter>,
      )
    })
    await flush()

    expect(container.textContent).toContain('Verified (manual sync)')
    expect(container.textContent).toContain('1 verified (manual sync)')
    expect(container.textContent).not.toContain('1 syncing')
    expect(container.textContent).toContain('Repo not linked')
    expect(container.textContent).toContain('No repository is linked for Capstone.')
  })

  it('refreshes invitation acceptance and shows only applicable setup tasks for a self-paced draft', async () => {
    const cohort = {
      id: 8,
      course_delivery: 'self_paced',
      class_setup_available: true,
      features: { class_channels: true },
    } as unknown as CohortDetail
    const setup = {
      dates: [{ key: 'end_date', label: 'Cohort end date', date: null, editable: false }],
      curriculum: { ready: true, missing: [] },
      staff_confirmed: true,
      chat_issues: [{ key: 'chat:visibility', code: 'visibility_conflict', label: 'Class chat', reason: 'Review conversation visibility.' }],
      sessions: {},
      meetings: null,
      invitations: { total: 1, invited: 1, accepted: 0, pending: 1, expired: 0, not_invited: 0 },
    }
    const load = vi.spyOn(api, 'getCohortSetupChecklist')
      .mockResolvedValueOnce({ data: setup, error: null })
      .mockResolvedValueOnce({
        data: { ...setup, invitations: { ...setup.invitations, accepted: 1, pending: 0 } },
        error: null,
      })
      .mockResolvedValueOnce({
        data: {
          ...setup,
          curriculum: { ready: false, missing: [{ id: 12, name: 'Practice module' }] },
          invitations: { total: 2, invited: 0, accepted: 0, pending: 0, expired: 0, not_invited: 0 },
        },
        error: null,
      })
    await act(async () => root.render(<MemoryRouter><CohortSetupChecklist cohort={cohort} /></MemoryRouter>))
    expect(container.textContent).toContain('1 invited · 0 accepted')
    expect(container.textContent).toContain('Awaiting acceptance')
    expect(container.textContent).toContain('Review conversation visibility.')
    expect(container.querySelector('a[href="/admin/cohorts/8?tab=settings#cohort-dates"]')).not.toBeNull()
    expect(container.textContent).not.toMatch(/Live classes|Office hours|Meetings/)

    await act(async () => window.dispatchEvent(new Event('focus')))
    expect(load).toHaveBeenCalledTimes(2)
    expect(container.textContent).toContain('1 invited · 1 accepted')
    expect(container.textContent).not.toContain('Awaiting acceptance')

    await act(async () => window.dispatchEvent(new Event('focus')))
    const invitations = [...container.querySelectorAll('li')].find(item => item.textContent?.includes('Student invitations'))
    expect(invitations?.textContent).toContain('Ready')
    expect(invitations?.textContent).toContain('0 invited · 0 accepted · 2 already members')
    const moduleLink = container.querySelector('a[data-record-link="module"]')
    expect(moduleLink?.parentElement?.textContent).toBe('Practice module needs to be assigned.')
    expect(moduleLink?.classList.contains('min-h-11')).toBe(true)
    expect(moduleLink?.classList.contains('sm:min-h-11')).toBe(false)
  })

  it('shows a retry for a date settings load error without a deep link', async () => {
    const load = vi.spyOn(api, 'getCohortSetupChecklist')
      .mockResolvedValueOnce({ data: null, error: 'Service unavailable.', status: 503 })
      .mockResolvedValueOnce({
        data: {
          dates: [{ key: 'date:orientation', label: 'Orientation date', date: null, editable: true }],
          curriculum: { ready: false, missing: [] },
          staff_confirmed: false,
          chat_issues: [],
          sessions: {},
          meetings: null,
          invitations: { total: 0, invited: 0, accepted: 0, pending: 0, expired: 0, not_invited: 0 },
        },
        error: null,
      })
    await act(async () => root.render(
      <MemoryRouter initialEntries={['/admin/cohorts/8?tab=settings']}>
        <CohortSetupDateSettings cohortId={8} />
      </MemoryRouter>,
    ))
    const alert = container.querySelector('[role="alert"]')
    expect(alert?.textContent).toContain('Service unavailable.')
    const retry = alert?.querySelector('button')
    expect(retry?.textContent).toBe('Retry')

    await act(async () => retry?.click())
    expect(load).toHaveBeenCalledTimes(2)
    expect(container.querySelector('[role="alert"]')).toBeNull()
    expect(container.textContent).toContain('Template and phase dates')
  })

  it('renders CohortSetupChecklist invitation states accurately (0 enrolled, uninvited, pending, failed, all signed in)', async () => {
    const makeCohort = (students: Array<Record<string, unknown>>) => ({
      id: 4,
      name: 'Spring Cohort',
      status: 'active',
      start_date: '2026-12-01',
      end_date: '2027-03-01',
      course_delivery: 'guided' as const,
      enrolled_count: students.length,
      active_count: students.length,
      seat_limit: 20,
      seats_taken: students.length,
      public_checkout_enabled: true,
      support_instructor_id: 7,
      offering_readiness: {
        curriculum_assigned: true,
        price_set: true,
        price_verified: false,
        support_instructor_set: true,
        published_content: true,
        cohort_active: true,
      },
      modules: [{ id: 1, name: 'Week 1', unlocked: true, effective_unlock_date: '2026-12-01' }],
      students,
    })

    // 1. Zero students enrolled
    await act(async () => {
      root.render(
        <MemoryRouter>
          <CohortSetupChecklist cohort={makeCohort([]) as unknown as CohortDetail} />
        </MemoryRouter>,
      )
    })
    expect(container.textContent).toContain('Setup checklist')
    expect(container.textContent).toContain('Small class')
    expect(container.textContent).toContain('Needed: Student access')
    expect(container.textContent).toContain('No students enrolled yet.')
    expect(container.textContent).not.toContain('All 0 enrolled')
    expect(container.textContent).toContain('Add students')

    // 2. Existing account can access the cohort without an invitation email.
    await act(async () => {
      root.render(
        <MemoryRouter>
          <CohortSetupChecklist
            cohort={makeCohort([
              { enrollment_id: 1, user_id: 10, full_name: 'Uninvited Learner', email: 'u@example.com', last_sign_in_at: null, invited_at: null, invite_pending: false, invite_delivery_status: 'accepted' },
            ]) as unknown as CohortDetail}
          />
        </MemoryRouter>,
      )
    })
    expect(container.textContent).toContain('Ready: Student access')
    expect(container.textContent).toContain('Accounts ready (1 of 1) · Joined cohort (0) · Not yet joined (1). No invite email recorded (1).')

    // 3. Pending invite awaiting sign-in -> ready with pending summary
    await act(async () => {
      root.render(
        <MemoryRouter>
          <CohortSetupChecklist
            cohort={makeCohort([
              { enrollment_id: 1, user_id: 10, full_name: 'Pending Learner', email: 'p@example.com', last_sign_in_at: null, invited_at: '2026-11-24T00:00:00Z', invite_pending: true, invite_delivery_status: 'sent' },
            ]) as unknown as CohortDetail}
          />
        </MemoryRouter>,
      )
    })
    expect(container.textContent).toContain('Ready: Student access')
    expect(container.textContent).toContain('Accounts ready (0 of 1) · Joined cohort (0) · Not yet joined (1). Invite email sent (1).')
    expect(container.textContent).toContain('View students')

    // Queuing does not establish access, even with an enrollment invitation timestamp.
    await act(async () => {
      root.render(
        <MemoryRouter>
          <CohortSetupChecklist
            cohort={makeCohort([
              { enrollment_id: 1, user_id: 10, invited_at: '2026-11-24T00:00:00Z', invite_pending: true, invite_delivery_status: 'queued' },
            ]) as unknown as CohortDetail}
          />
        </MemoryRouter>,
      )
    })
    expect(container.textContent).toContain('Needed: Student access')
    expect(container.textContent).toContain('Invite email queued (1)')

    // 4. Failed invite -> needed with retry CTA
    await act(async () => {
      root.render(
        <MemoryRouter>
          <CohortSetupChecklist
            cohort={makeCohort([
              { enrollment_id: 1, user_id: 10, full_name: 'Failed Learner', email: 'f@example.com', last_sign_in_at: null, invited_at: '2026-11-24T00:00:00Z', invite_pending: true, invite_delivery_status: 'failed' },
            ]) as unknown as CohortDetail}
          />
        </MemoryRouter>,
      )
    })
    expect(container.textContent).toContain('Needed: Student access')
    expect(container.textContent).toContain('Invite email send unconfirmed (1)')
    expect(container.textContent).toContain('Retry invitations')

    // 4b. Expired invite -> needed with resend CTA (never marked ready)
    await act(async () => {
      root.render(
        <MemoryRouter>
          <CohortSetupChecklist
            cohort={makeCohort([
              { enrollment_id: 1, user_id: 10, full_name: 'Expired Learner', email: 'e@example.com', last_sign_in_at: null, invited_at: '2026-10-01T00:00:00Z', invite_pending: true, invite_delivery_status: 'sent', invite_state: 'expired' },
            ]) as unknown as CohortDetail}
          />
        </MemoryRouter>,
      )
    })
    expect(container.textContent).toContain('Needed: Student access')
    expect(container.textContent).toContain('Invite link expired (1)')
    expect(container.textContent).toContain('Resend expired invites')

    // 5. Past sign-in and cohort entry can differ.
    await act(async () => {
      root.render(
        <MemoryRouter>
          <CohortSetupChecklist
            cohort={makeCohort([
              { enrollment_id: 1, user_id: 10, full_name: 'A', email: 'a@example.com', last_sign_in_at: '2026-11-24T01:00:00Z', invited_at: '2026-11-23T00:00:00Z', invite_pending: false, invite_delivery_status: 'accepted' },
              { enrollment_id: 2, user_id: 11, joined_at: '2026-11-24T02:00:00Z', full_name: 'B', email: 'b@example.com', last_sign_in_at: '2026-11-24T02:00:00Z', invited_at: '2026-11-23T00:00:00Z', invite_pending: false, invite_delivery_status: 'accepted', invite_sent_at: '2026-11-23T00:00:00Z' },
            ]) as unknown as CohortDetail}
          />
        </MemoryRouter>,
      )
    })
    expect(container.textContent).toContain('Ready: Student access')
    expect(container.textContent).toContain('Accounts ready (2 of 2) · Joined cohort (1) · Not yet joined (1). No invite email recorded (1) · Invite email sent (1).')
    expect(container.textContent).toContain('View students')
  })

  it('renders read-only SchoolIdentityPreview from API response', async () => {
    vi.spyOn(api, 'getSchoolIdentity').mockResolvedValue({
      data: {
        school_identity: {
          name: 'Pacific Dev Academy',
          product_name: 'Pacific Learn',
          abbreviation: 'PDA',
          short_name: 'Pacific Dev',
          support_email: 'help@pacific.example',
          email_sender: 'Pacific Dev <help@pacific.example>',
          time_zone: 'Pacific/Guam',
          time_zone_label: 'Guam (ChST, UTC+10)',
          site_url: 'https://pacific.example/',
          app_url: 'https://learn.pacific.example',
          frontend_origin: 'https://learn.pacific.example',
          sender_display_name: 'Pacific Dev',
          source: 'deployment',
          school_id: null,
          slug: null,
          logo_url: null,
          accent_color: null,
          platform_name: 'Hafa Class',
        },
      },
      error: null,
    })
    vi.spyOn(api, 'getSchools').mockResolvedValue({ data: { schools: [] }, error: null })

    await act(async () => {
      root.render(
        <MemoryRouter>
          <SchoolIdentityPreview />
        </MemoryRouter>,
      )
    })
    await flush()

    expect(container.textContent).toContain('Pacific Dev Academy')
    expect(container.textContent).toContain('help@pacific.example')
    expect(container.textContent).toContain('Guam (ChST, UTC+10)')
  })
  it('reports a school list outage and clears the warning when access is denied', async () => {
    vi.spyOn(api, 'getSchoolIdentity').mockResolvedValue({ data: null, error: 'Identity unavailable' })
    vi.spyOn(api, 'getSchools')
      .mockResolvedValueOnce({ data: null, error: 'Unavailable', status: 503 })
      .mockResolvedValueOnce({ data: null, error: 'Forbidden', status: 403 })

    await act(async () => {
      root.render(<MemoryRouter><SchoolIdentityPreview /></MemoryRouter>)
    })
    await flush()
    expect(container.textContent).toContain('Could not load suppressed email counts.')
    const refresh = Array.from(container.querySelectorAll('button')).find((button) => button.textContent?.includes('Refresh'))
    await act(async () => refresh?.click())
    await flush()
    expect(container.textContent).not.toContain('Could not load suppressed email counts.')
    expect(container.textContent).not.toContain('Forbidden')
  })

})
