// @vitest-environment jsdom
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { renderBrandTemplate } from '../../brand-build'
import { brand, createBrand, publicBrand } from './brand'
import { pageTitle, TERMS } from './glossary'
import { documentTitleForPath } from './pageTitles'
import {
  applySchoolBrand, applySchoolFavicon, beginSchoolBrandSignOut, identityTag, isSchoolBrandPending, resetSchoolBrand,
  resolveSchoolBrandIdentity, safeLogoUrl, SCHOOL_BRAND_HINT_KEY, startSchoolBrand, type SessionSchoolBrand,
} from './schoolBrand'
import { signOutViewer } from './signOutViewer'

const demo: SessionSchoolBrand = {
  source: 'school', school_id: 2, slug: 'actualize-demo', name: 'Actualize', product_name: 'Actualize',
  abbreviation: 'Actualize', short_name: 'Actualize', support_email: 'support@example.com', logo_url: null,
  accent_color: '#0b98d8', action_color: '#0874a4', time_zone: 'America/Chicago', time_zone_label: 'CST', platform_name: 'Hafa Class',
  platform_byline: 'Hafa Class by Shimizu Technology',
}
const deployment: SessionSchoolBrand = { ...demo, source: 'deployment', school_id: null, slug: null, accent_color: null, action_color: null, name: 'ignored' }
const hint = () => JSON.parse(localStorage.getItem(SCHOOL_BRAND_HINT_KEY) || 'null')

afterEach(() => {
  resetSchoolBrand()
  localStorage.clear()
  document.head.innerHTML = ''
})

describe('school brand', () => {
  it('keeps the build brand for the deployment source (CSG today)', () => {
    applySchoolBrand(deployment, 'user_csg')
    expect(brand).toMatchObject({ schoolName: 'Code School of Guam', productName: 'CSG Learn', logoSrc: '/CSG-Logo.png', platformByline: '' })
    expect(document.documentElement.dataset.schoolBrand).toBeUndefined()
    expect(hint()).toBeNull()
    expect(documentTitleForPath('/dashboard')).toBe('Today · CSG Learn')
    expect(TERMS.contactSchool).toBe('Contact CSG')
  })

  it('applies a school brand and its palette to the signed-in app; public pages keep the build brand', () => {
    applySchoolBrand(demo, 'user_wren')
    expect(brand).toMatchObject({ source: 'school', schoolName: 'Actualize', supportEmail: 'support@example.com', logoSrc: '', accentColor: '#0b98d8' })
    const style = document.documentElement.style
    expect(document.documentElement.dataset.schoolBrand).toBe('school')
    expect(style.getPropertyValue('--school-accent')).toBe('#0b98d8')
    expect(style.getPropertyValue('--school-light-action')).toBe('#0874a4')
    expect(style.getPropertyValue('--school-dark-action')).not.toBe('')
    expect(documentTitleForPath('/dashboard')).toBe('Today · Actualize')
    expect(pageTitle(null)).toBe('Actualize')
    expect(documentTitleForPath('/privacy')).toBe('Privacy policy · CSG Learn')
    expect(publicBrand.schoolName).toBe('Code School of Guam')
    expect(hint()).toEqual({ subject: identityTag('user_wren'), brand: expect.objectContaining({ name: 'Actualize' }) })
    expect(JSON.stringify(hint())).not.toContain('user_wren')
  })

  it('accepts only https logos with a host and no credentials, or app paths', () => {
    expect(safeLogoUrl('https://example.com/logo.svg')).toBe('https://example.com/logo.svg')
    expect(safeLogoUrl('/qa-demo-brand/actualize-logo.png')).toBe('/qa-demo-brand/actualize-logo.png')
    for (const bad of ['javascript:alert(1)', '//evil.example/x.png', 'http://example.com/x.png', 'https://user:pw@example.com/x.png', 'https:///x.png']) {
      expect(safeLogoUrl(bad), bad).toBe('')
    }
  })

  it('a reload stays neutral until identity is known, then uses only that user\'s hint', () => {
    applySchoolBrand(demo, 'user_wren')
    Object.assign(brand, publicBrand, { source: 'deployment', accentColor: null, actionColor: null })
    startSchoolBrand('/privacy')
    expect(isSchoolBrandPending()).toBe(false)
    startSchoolBrand('/dashboard')
    expect(isSchoolBrandPending()).toBe(true)

    resolveSchoolBrandIdentity('user_someone_else')
    expect(isSchoolBrandPending()).toBe(false)
    expect(brand.schoolName).toBe('Code School of Guam')
    expect(hint()).toBeNull()

    applySchoolBrand(demo, 'user_wren')
    Object.assign(brand, publicBrand, { source: 'deployment', accentColor: null, actionColor: null })
    startSchoolBrand('/dashboard')
    resolveSchoolBrandIdentity('user_wren')
    expect(brand.schoolName).toBe('Actualize')
  })

  it('signOutViewer clears the brand before Clerk runs, and restores it if sign-out fails', async () => {
    applySchoolBrand(demo, 'user_wren')
    const seen: string[] = []
    await signOutViewer(async () => { seen.push(brand.schoolName, String(hint())) })
    expect(seen).toEqual(['Code School of Guam', 'null'])

    applySchoolBrand(demo, 'user_wren')
    await expect(signOutViewer(async () => { throw new Error('offline') })).rejects.toThrow('offline')
    expect(brand.schoolName).toBe('Actualize')
    expect(hint()?.subject).toBe(identityTag('user_wren'))

    const undo = beginSchoolBrandSignOut()
    expect(brand.source).toBe('deployment')
    undo()
    expect(brand.source).toBe('school')
  })

  it('follows a sign-out in another tab', () => {
    applySchoolBrand(demo, 'user_wren')
    window.dispatchEvent(new StorageEvent('storage', { key: SCHOOL_BRAND_HINT_KEY, oldValue: '{}', newValue: null }))
    expect(brand.source).toBe('deployment')
  })

  it('ignores a corrupt or old-format hint', () => {
    localStorage.setItem(SCHOOL_BRAND_HINT_KEY, '{not json')
    startSchoolBrand('/dashboard')
    expect(isSchoolBrandPending()).toBe(false)
    localStorage.setItem(SCHOOL_BRAND_HINT_KEY, JSON.stringify({ name: 'Actualize', support_email: 'x@example.com' }))
    startSchoolBrand('/dashboard')
    expect(isSchoolBrandPending()).toBe(false)
  })

  it('shows the school tab icon on signed-in pages and restores the build icon elsewhere', () => {
    document.head.innerHTML = '<link rel="icon" href="/favicon.ico"><link rel="icon" type="image/png" href="/favicon-32x32.png">'
    const icons = () => Array.from(document.querySelectorAll('link[rel~="icon"]')).map((link) => link.getAttribute('href'))
    applySchoolFavicon('/dashboard')
    expect(icons()).toEqual(['/favicon.ico', '/favicon-32x32.png'])

    applySchoolBrand(demo, 'user_wren')
    applySchoolFavicon('/dashboard')
    expect(icons().every((href) => href?.startsWith('data:image/svg+xml,'))).toBe(true)
    expect(decodeURIComponent(icons()[0] || '')).toContain('>A</text>')
    applySchoolFavicon('/privacy')
    expect(icons()).toEqual(['/favicon.ico', '/favicon-32x32.png'])

    applySchoolBrand({ ...demo, logo_url: '/qa-demo-brand/actualize-logo.png' }, 'user_wren')
    applySchoolFavicon('/dashboard')
    expect(icons()).toEqual(['/qa-demo-brand/actualize-logo.png', '/qa-demo-brand/actualize-logo.png'])
    resetSchoolBrand()
    applySchoolFavicon('/dashboard')
    expect(icons()).toEqual(['/favicon.ico', '/favicon-32x32.png'])
  })

  it('index.html reads the same hint key and identity hash before the bundle loads', () => {
    const html = renderBrandTemplate(readFileSync(resolve(__dirname, '../../index.html'), 'utf8'), createBrand())
    expect(html).toContain(`localStorage.getItem('${SCHOOL_BRAND_HINT_KEY}')`)
    expect(html).toContain('0x811c9dc5')
    expect(html).toContain('<title>CSG Learn · Code School of Guam</title>')
    // The boot script's FNV-1a matches identityTag.
    const fnv = (subject: string) => { let h = 0x811c9dc5; for (let i = 0; i < subject.length; i += 1) { h ^= subject.charCodeAt(i); h = Math.imul(h, 0x01000193) >>> 0 } return h.toString(36) }
    expect(fnv('user_2abcXYZ')).toBe(identityTag('user_2abcXYZ'))
  })
})

vi.mock('./gradingDrafts', () => ({ beginGradingDraftSignOut: () => () => {} }))
