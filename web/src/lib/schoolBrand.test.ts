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
  awaitSchoolBrandSession, safeLogoUrl, SCHOOL_BRAND_HINT_KEY, startSchoolBrand, type SessionSchoolBrand,
} from './schoolBrand'
import { signOutViewer } from './signOutViewer'
import { readPlaybackRate, rememberPlaybackRate } from './playbackRate'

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
  delete document.documentElement.dataset.bootBrand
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

  it('drops the boot styling and waits for Rails even when the hint matches the viewer', () => {
    localStorage.setItem(SCHOOL_BRAND_HINT_KEY, JSON.stringify({ subject: identityTag('user_wren'), brand: demo }))
    document.documentElement.dataset.bootBrand = 'school'
    document.documentElement.style.setProperty('--school-accent', '#0b98d8')
    document.title = 'Actualize'
    startSchoolBrand('/privacy')
    expect(isSchoolBrandPending()).toBe(false)
    startSchoolBrand('/dashboard')
    expect(isSchoolBrandPending()).toBe(true)
    expect(document.title).toBe('Loading…')
    expect(document.documentElement.style.getPropertyValue('--school-accent')).toBe('')
    expect(brand.source).toBe('deployment')
    expect(hint()?.brand.name).toBe('Actualize')

    applySchoolBrand({ ...demo, name: 'School B', product_name: 'School B' }, 'user_wren')
    expect(isSchoolBrandPending()).toBe(false)
    expect(brand.schoolName).toBe('School B')
    expect(hint()?.brand.name).toBe('School B')
  })

  it('signOutViewer clears the brand before Clerk runs, and restores it if sign-out fails', async () => {
    applySchoolBrand(demo, 'user_wren')
    const seen: string[] = []
    await signOutViewer(async () => { seen.push(brand.schoolName, String(hint())) })
    expect(seen).toEqual(['Code School of Guam', 'null'])

    applySchoolBrand(demo, 'user_wren')
    rememberPlaybackRate(17, 1.5)
    await expect(signOutViewer(async () => {
      expect(readPlaybackRate(17)).toBe(1)
      rememberPlaybackRate(17, 1.25)
      throw new Error('offline')
    })).rejects.toThrow('offline')
    expect(brand.schoolName).toBe('Actualize')
    expect(hint()?.subject).toBe(identityTag('user_wren'))
    expect(readPlaybackRate(17)).toBe(1)

    const undo = beginSchoolBrandSignOut()
    expect(brand.source).toBe('deployment')
    undo()
    expect(brand.source).toBe('school')
  })

  it('follows a sign-out in another tab', () => {
    applySchoolBrand(demo, 'user_wren')
    window.dispatchEvent(new StorageEvent('storage', { key: SCHOOL_BRAND_HINT_KEY, oldValue: '{}', newValue: null }))
    expect(brand.source).toBe('deployment')
    expect(isSchoolBrandPending()).toBe(true)
  })

  it('ignores a failed sign-out rollback after a newer session or viewer starts', () => {
    applySchoolBrand(demo, 'user_wren')
    const undoAfterSession = beginSchoolBrandSignOut()
    applySchoolBrand({ ...demo, name: 'School B' }, 'user_wren')
    undoAfterSession()
    expect(brand.schoolName).toBe('School B')
    expect(hint()?.brand.name).toBe('School B')

    const undoAfterViewer = beginSchoolBrandSignOut()
    awaitSchoolBrandSession('other_user')
    undoAfterViewer()
    expect(brand.source).toBe('deployment')
    expect(hint()).toBeNull()
  })

  it('leaves another tab’s hint in place on sign-out rollback', () => {
    applySchoolBrand(demo, 'user_wren')
    const undo = beginSchoolBrandSignOut()
    const otherHint = JSON.stringify({ subject: identityTag('other_user'), brand: { ...demo, name: 'School B' } })
    localStorage.setItem(SCHOOL_BRAND_HINT_KEY, otherHint)

    undo()
    expect(brand.schoolName).toBe('Actualize')
    expect(localStorage.getItem(SCHOOL_BRAND_HINT_KEY)).toBe(otherHint)
  })

  it.each([
    null, '{not json', '{"name":"Actualize"}', JSON.stringify({ subject: identityTag('other_user'), brand: demo }),
  ])('keeps the CSG cold-load title and favicon with no matching hint (%s)', (storedHint) => {
    document.head.innerHTML = '<title>CSG Learn · Code School of Guam</title><link rel="icon" sizes="any" href="/favicon.ico">'
    if (storedHint !== null) localStorage.setItem(SCHOOL_BRAND_HINT_KEY, storedHint)
    startSchoolBrand('/dashboard')
    expect(document.documentElement.dataset.bootBrand).toBeUndefined()
    expect(document.title).toBe('CSG Learn · Code School of Guam')

    awaitSchoolBrandSession('user_csg')
    expect(isSchoolBrandPending()).toBe(false)
    document.title = documentTitleForPath('/dashboard')
    applySchoolFavicon('/dashboard')
    expect(document.title).toBe('Today · CSG Learn')
    expect(document.querySelector('link[rel="icon"]')?.outerHTML).toBe('<link rel="icon" sizes="any" href="/favicon.ico">')
  })

  it('shows the school tab icon on signed-in pages and restores the build icon elsewhere', () => {
    document.head.innerHTML = '<link rel="icon" sizes="any" href="/favicon.ico"><link rel="icon" type="image/png" sizes="32x32" href="/favicon-32x32.png">'
    const icons = () => Array.from(document.querySelectorAll('link[rel~="icon"]'))
    const attributes = () => icons().map((link) => ['href', 'type', 'sizes'].map((attribute) => link.getAttribute(attribute)))
    const originals = [['/favicon.ico', null, 'any'], ['/favicon-32x32.png', 'image/png', '32x32']]
    applySchoolFavicon('/dashboard')
    expect(attributes()).toEqual(originals)

    applySchoolBrand(demo, 'user_wren')
    applySchoolFavicon('/dashboard')
    expect(attributes().every(([href, type, sizes]) => href?.startsWith('data:image/svg+xml,') && type === null && sizes === null)).toBe(true)
    expect(decodeURIComponent(attributes()[0][0] || '')).toContain('>A</text>')
    applySchoolFavicon('/privacy')
    expect(attributes()).toEqual(originals)

    applySchoolBrand({ ...demo, logo_url: 'https://example.com/logo.svg' }, 'user_wren')
    applySchoolFavicon('/dashboard')
    expect(attributes()).toEqual([['https://example.com/logo.svg', null, null], ['https://example.com/logo.svg', null, null]])
    resetSchoolBrand()
    applySchoolFavicon('/dashboard')
    expect(attributes()).toEqual(originals)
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
