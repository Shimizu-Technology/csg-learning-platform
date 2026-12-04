// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { renderToStaticMarkup } from 'react-dom/server'
import { MemoryRouter } from 'react-router-dom'
import { describe, expect, it, vi } from 'vitest'
import { brand } from '../../lib/brand'
import { applySchoolBrand, resetSchoolBrand } from '../../lib/schoolBrand'

vi.mock('../../lib/api', () => ({ api: { acceptCommunityPolicy: vi.fn() } }))

import { CommunityStandardsGate } from './CommunityStandardsGate'

describe('CommunityStandardsGate', () => {
  it('uses a plain "Agree and continue" action and the product name', () => {
    const html = renderToStaticMarkup(<MemoryRouter><CommunityStandardsGate version="2026-08-17" accountEmail="maria@example.com" onSignOut={() => {}} onAccepted={async () => {}} /></MemoryRouter>)
    expect(html).toContain('Agree and continue')
    expect(html).toContain('Welcome to CSG Learn')
    expect(html).toContain('Signed in as')
    expect(html).toContain('maria@example.com')
    expect(html).toContain('Use a different account')
    expect(html).not.toContain('CSG Connect')
    expect(html).toMatch(/<h1[^>]*font-display/)
    expect(html).toContain(`href="mailto:${brand.supportEmail}"`)
  })

  it('requires agreement and shows policy links and the active school support address', async () => {
    const supportEmail = 'support@harbor.example.test'
    applySchoolBrand({
      source: 'school', school_id: 1, slug: 'harbor', name: 'Harbor Demo School', product_name: 'Harbor Learn',
      short_name: 'Harbor', abbreviation: 'Harbor', support_email: supportEmail,
      time_zone: 'America/Chicago', time_zone_label: 'CT',
      accent_color: null, action_color: null, logo_url: null, platform_name: '', platform_byline: '',
    })
    const container = document.createElement('div')
    const root = createRoot(container)

    try {
      await act(async () => {
        root.render(<MemoryRouter><CommunityStandardsGate version="2026-08-17" onAccepted={async () => {}} /></MemoryRouter>)
      })
      const agree = container.querySelector<HTMLInputElement>('input[type="checkbox"]')!
      const submit = [...container.querySelectorAll('button')].find((button) => button.textContent === 'Agree and continue')!
      expect(agree.checked).toBe(false)
      expect(submit.disabled).toBe(true)
      act(() => agree.click())
      expect(submit.disabled).toBe(false)
      expect(container.querySelector('a[href="/terms"]')?.textContent).toMatch(/terms and community guidelines/i)
      expect(container.querySelector('a[href="/privacy"]')?.textContent).toMatch(/privacy policy/i)
      expect(container.textContent).toContain('You only need to agree once.')
      const support = container.querySelector(`a[href="mailto:${supportEmail}"]`)
      expect(support?.textContent).toBe('Email support')
      expect(support?.getAttribute('aria-label')).toBe('Email support')
      expect(support?.classList.contains('rounded-md')).toBe(true)
      expect(support?.nextElementSibling?.textContent).toBe(supportEmail)
    } finally {
      act(() => root.unmount())
      resetSchoolBrand()
    }
  })
})
