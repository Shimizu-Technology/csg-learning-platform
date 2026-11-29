// @vitest-environment jsdom
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { renderBrandTemplate } from '../../brand-build'
import { brand, createBrand, publicBrand } from './brand'
import { pageTitle, TERMS } from './glossary'
import { documentTitleForPath } from './pageTitles'
import { applySchoolBrand, applySchoolBrandHint, resetSchoolBrand, SCHOOL_BRAND_HINT_KEY, type SessionSchoolBrand } from './schoolBrand'

const demo: SessionSchoolBrand = {
  source: 'school', school_id: 2, slug: 'actualize-demo', name: 'Actualize demo', product_name: 'Actualize demo',
  abbreviation: 'Actualize demo', short_name: 'Actualize demo', support_email: 'support@example.com', logo_url: null,
  accent_color: '#0f766e', action_color: '#0f766e', time_zone: 'America/Chicago', time_zone_label: 'CST', platform_name: 'Hafa Class',
  platform_byline: 'Hafa Class by Shimizu Technology',
}
const deployment: SessionSchoolBrand = { ...demo, source: 'deployment', school_id: null, slug: null, accent_color: null, name: 'ignored' }

afterEach(() => {
  resetSchoolBrand(document)
  localStorage.clear()
})

describe('school brand', () => {
  it('keeps the build brand for the deployment source (CSG today)', () => {
    applySchoolBrand(deployment, document)
    expect(brand.schoolName).toBe('Code School of Guam')
    expect(brand.productName).toBe('CSG Learn')
    expect(brand.logoSrc).toBe('/CSG-Logo.png')
    expect(brand.platformByline).toBe('')
    expect(document.documentElement.dataset.schoolBrand).toBeUndefined()
    expect(localStorage.getItem(SCHOOL_BRAND_HINT_KEY)).toBeNull()
    expect(documentTitleForPath('/dashboard')).toBe('Today · CSG Learn')
    expect(TERMS.contactSchool).toBe('Contact CSG')
  })

  it('applies a school brand to the signed-in app and leaves public pages on the build brand', () => {
    applySchoolBrand(demo, document)
    expect(brand).toMatchObject({ source: 'school', schoolName: 'Actualize demo', supportEmail: 'support@example.com', logoSrc: '', accentColor: '#0f766e', platformByline: 'Hafa Class by Shimizu Technology' })
    expect(document.documentElement.dataset.schoolBrand).toBe('school')
    expect(document.documentElement.style.getPropertyValue('--school-accent')).toBe('#0f766e')
    expect(document.documentElement.style.getPropertyValue('--school-action')).toBe('#0f766e')
    applySchoolBrand({ ...demo, accent_color: '#0b98d8', action_color: '#097db1' }, document)
    expect(document.documentElement.style.getPropertyValue('--school-accent')).toBe('#0b98d8')
    expect(document.documentElement.style.getPropertyValue('--school-action')).toBe('#097db1')
    applySchoolBrand(demo, document)
    expect(documentTitleForPath('/dashboard')).toBe('Today · Actualize demo')
    expect(documentTitleForPath('/admin')).toBe('Today · Actualize demo')
    expect(pageTitle(null)).toBe('Actualize demo')
    expect(TERMS.contactSchool).toBe('Contact Actualize demo')
    expect(documentTitleForPath('/privacy')).toBe('Privacy policy · CSG Learn')
    expect(publicBrand.schoolName).toBe('Code School of Guam')
  })

  it('rejects unsafe logos and accents from the payload', () => {
    applySchoolBrand({ ...demo, logo_url: 'javascript:alert(1)', accent_color: 'red' }, document)
    expect(brand.logoSrc).toBe('')
    expect(brand.accentColor).toBeNull()
    applySchoolBrand({ ...demo, logo_url: '//evil.example/x.png' }, document)
    expect(brand.logoSrc).toBe('')
    applySchoolBrand({ ...demo, logo_url: 'https://example.com/logo.svg' }, document)
    expect(brand.logoSrc).toBe('https://example.com/logo.svg')
  })

  it('remembers the brand for the next load on app pages only, and forgets it on sign-out', () => {
    applySchoolBrand(demo, document)
    resetSchoolBrand()
    expect(localStorage.getItem(SCHOOL_BRAND_HINT_KEY)).toBeNull()

    applySchoolBrand(demo, document)
    Object.assign(brand, publicBrand, { source: 'deployment', accentColor: null })
    applySchoolBrandHint('/privacy', document)
    expect(brand.schoolName).toBe('Code School of Guam')
    applySchoolBrandHint('/dashboard', document)
    expect(brand.schoolName).toBe('Actualize demo')
    expect(JSON.parse(localStorage.getItem(SCHOOL_BRAND_HINT_KEY) || '{}')).not.toHaveProperty('time_zone')
  })

  it('ignores a corrupt hint', () => {
    localStorage.setItem(SCHOOL_BRAND_HINT_KEY, '{not json')
    applySchoolBrandHint('/dashboard', document)
    expect(brand.schoolName).toBe('Code School of Guam')
  })

  it('index.html reads the same hint key before the bundle loads', () => {
    const html = renderBrandTemplate(readFileSync(resolve(__dirname, '../../index.html'), 'utf8'), createBrand())
    expect(html).toContain(`localStorage.getItem('${SCHOOL_BRAND_HINT_KEY}')`)
    expect(html).toContain('<title>CSG Learn · Code School of Guam</title>')
  })
})
