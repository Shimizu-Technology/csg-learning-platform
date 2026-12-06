// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api, type AiPublicDisclosure } from '../../lib/api'
import { applySchoolBrand, resetSchoolBrand, type SessionSchoolBrand } from '../../lib/schoolBrand'
import { PrivacyPolicyPage } from '../../pages/Legal'
import { AiFeatureDisclosureSection } from './AiFeatureDisclosureSection'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const auth = vi.hoisted(() => ({
  isSignedIn: false,
  isLoading: false,
  schoolSlug: null as string | null,
  schoolFeatures: {} as Record<string, boolean>,
  user: null as { community_policy?: { privacy_url?: string; terms_url?: string } } | null,
}))

vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => auth }))
vi.mock('../../lib/studentExperience', () => ({ useStudentExperience: () => ({ v2: false }) }))

const csgGradingDisclosure: AiPublicDisclosure = {
  feature_key: 'grading',
  status: 'active',
  policy_version: '2026-12-v1',
  effective_on: '2026-12-06',
  disclosure_summary: 'Approved CSG grading disclosure explaining Anthropic Claude handling and manual-review opt-out.',
  school_slug: 'csg',
}

const retiredStudyHelperDisclosure: AiPublicDisclosure = {
  feature_key: 'study_helper',
  status: 'retired',
  policy_version: '2026-12-v1',
  effective_on: '2026-12-01',
  disclosure_summary: 'Retired study helper disclosure for previously processed sessions.',
  school_slug: 'csg',
}

const demoSchoolDisclosure: AiPublicDisclosure = {
  feature_key: 'study_helper',
  status: 'active',
  policy_version: 'demo-v1',
  effective_on: '2026-12-10',
  disclosure_summary: 'Demo School-specific AI study helper disclosure.',
  school_slug: 'demo',
}

const demoBrand = {
  source: 'school',
  name: 'Demo School',
  product_name: 'Demo School',
  short_name: 'Demo',
  abbreviation: 'DS',
  support_email: 'support@demo.example.test',
  platform_name: 'Hafa Class',
} as SessionSchoolBrand

describe('AiFeatureDisclosureSection and Legal /privacy integration', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(async () => {
    await act(async () => {
      root.unmount()
    })
    container.remove()
    vi.restoreAllMocks()
    Object.assign(auth, {
      isSignedIn: false,
      isLoading: false,
      schoolSlug: null,
      schoolFeatures: {},
      user: null,
    })
    resetSchoolBrand()
  })

  it('renders nothing and no placeholder when disclosures are empty or errored', async () => {
    const spy = vi.spyOn(api, 'getPublicAiDisclosures').mockResolvedValue({
      data: { disclosures: [] },
      error: null,
    })

    await act(async () => {
      root.render(<AiFeatureDisclosureSection hostname="class.shimizu-technology.com" />)
    })

    expect(spy).toHaveBeenCalledWith(expect.objectContaining({
      authenticated: false,
      schoolSlug: null,
      hostname: 'class.shimizu-technology.com',
    }))
    expect(container.innerHTML).toBe('')

    spy.mockResolvedValueOnce({ data: null, error: 'Network error' })
    await act(async () => {
      root.render(<AiFeatureDisclosureSection hostname="learn.codeschoolofguam.com" />)
    })
    expect(container.innerHTML).toBe('')
  })

  it('renders nothing and does not fetch while auth state is still loading', async () => {
    const spy = vi.spyOn(api, 'getPublicAiDisclosures').mockResolvedValue({
      data: { disclosures: [csgGradingDisclosure] },
      error: null,
    })
    Object.assign(auth, { isLoading: true, isSignedIn: false, user: null })

    await act(async () => {
      root.render(<AiFeatureDisclosureSection hostname="learn.codeschoolofguam.com" />)
    })

    expect(spy).not.toHaveBeenCalled()
    expect(container.innerHTML).toBe('')
  })

  it('renders active and retired disclosures cleanly with stable anchor ids, labels, dates, policy version, and retention note', async () => {
    await act(async () => {
      root.render(
        <AiFeatureDisclosureSection
          disclosures={[csgGradingDisclosure, retiredStudyHelperDisclosure]}
        />,
      )
    })

    const section = container.querySelector('section#ai-feature-disclosures')
    expect(section).not.toBeNull()
    expect(container.querySelector('#ai-disclosure-grading')).not.toBeNull()
    expect(container.querySelector('#ai-disclosure-study_helper')).not.toBeNull()

    expect(container.textContent).toContain('AI-assisted features')
    expect(container.textContent).toContain('AI grading assistant')
    expect(container.textContent).toContain('Policy 2026-12-v1')
    expect(container.textContent).toContain('Effective December 6, 2026')
    expect(container.textContent).toContain(csgGradingDisclosure.disclosure_summary)

    expect(container.textContent).toContain('AI study helper')
    expect(container.textContent).toContain('Effective December 1, 2026')
    expect(container.textContent).toContain(retiredStudyHelperDisclosure.disclosure_summary)
    expect(container.textContent).toContain('This feature is retired for this school.')
  })

  it('scrolls to #ai-feature-disclosures when disclosures load asynchronously', async () => {
    window.history.replaceState(null, '', '/privacy#ai-feature-disclosures')
    const scrollIntoView = vi.fn()
    vi.spyOn(api, 'getPublicAiDisclosures').mockResolvedValue({
      data: { disclosures: [csgGradingDisclosure] },
      error: null,
    })
    const originalScrollIntoView = Element.prototype.scrollIntoView
    Element.prototype.scrollIntoView = scrollIntoView

    try {
      await act(async () => {
        root.render(<AiFeatureDisclosureSection hostname="learn.codeschoolofguam.com" />)
      })

      expect(container.querySelector('#ai-feature-disclosures')).not.toBeNull()
      expect(scrollIntoView).toHaveBeenCalledTimes(1)
    } finally {
      Element.prototype.scrollIntoView = originalScrollIntoView
      window.history.replaceState(null, '', '/')
    }
  })

  it('scopes signed-in CSG session on neutral host to authenticated CSG request', async () => {
    Object.assign(auth, { isSignedIn: true, isLoading: false, schoolSlug: 'csg', user: {} })
    const spy = vi.spyOn(api, 'getPublicAiDisclosures').mockResolvedValue({
      data: { disclosures: [csgGradingDisclosure] },
      error: null,
    })

    await act(async () => {
      root.render(<AiFeatureDisclosureSection hostname="class.shimizu-technology.com" />)
    })

    expect(spy).toHaveBeenCalledWith(expect.objectContaining({
      authenticated: true,
      schoolSlug: 'csg',
      hostname: null,
    }))
    expect(container.textContent).toContain('AI grading assistant')
    expect(container.textContent).toContain(csgGradingDisclosure.disclosure_summary)
  })

  it('scopes signed-out visitor on learn.codeschoolofguam.com to CSG host lookup', async () => {
    const spy = vi.spyOn(api, 'getPublicAiDisclosures').mockResolvedValue({
      data: { disclosures: [csgGradingDisclosure] },
      error: null,
    })

    await act(async () => {
      root.render(<AiFeatureDisclosureSection hostname="learn.codeschoolofguam.com" />)
    })

    expect(spy).toHaveBeenCalledWith(expect.objectContaining({
      authenticated: false,
      schoolSlug: null,
      hostname: 'learn.codeschoolofguam.com',
    }))
    expect(container.textContent).toContain(csgGradingDisclosure.disclosure_summary)
  })

  it('scopes signed-in non-CSG school session strictly to that school', async () => {
    applySchoolBrand(demoBrand)
    Object.assign(auth, { isSignedIn: true, isLoading: false, schoolSlug: 'demo', user: {} })
    const spy = vi.spyOn(api, 'getPublicAiDisclosures').mockResolvedValue({
      data: { disclosures: [demoSchoolDisclosure] },
      error: null,
    })

    await act(async () => {
      root.render(<AiFeatureDisclosureSection hostname="learn.codeschoolofguam.com" />)
    })

    expect(spy).toHaveBeenCalledWith(expect.objectContaining({
      authenticated: true,
      schoolSlug: 'demo',
      hostname: null,
    }))
    expect(container.textContent).toContain('AI study helper')
    expect(container.textContent).toContain(demoSchoolDisclosure.disclosure_summary)
    expect(container.textContent).not.toContain(csgGradingDisclosure.disclosure_summary)
  })

  it('leaves PrivacyPolicyPage completely free of AI copy when unapproved, and renders disclosure when approved', async () => {
    const spy = vi.spyOn(api, 'getPublicAiDisclosures').mockResolvedValue({
      data: { disclosures: [] },
      error: null,
    })

    await act(async () => {
      root.render(
        <MemoryRouter>
          <PrivacyPolicyPage />
        </MemoryRouter>,
      )
    })

    expect(container.textContent).toContain('Privacy policy')
    expect(container.textContent).not.toContain('AI-assisted features')
    expect(container.textContent).not.toContain('AI grading assistant')

    spy.mockResolvedValueOnce({
      data: { disclosures: [csgGradingDisclosure] },
      error: null,
    })
    Object.assign(auth, { isSignedIn: true, isLoading: false, schoolSlug: 'csg', user: {} })

    await act(async () => {
      root.render(
        <MemoryRouter>
          <PrivacyPolicyPage />
        </MemoryRouter>,
      )
    })

    expect(container.textContent).toContain('AI-assisted features')
    expect(container.textContent).toContain('AI grading assistant')
    expect(container.textContent).toContain(csgGradingDisclosure.disclosure_summary)
  })
})
