// @vitest-environment jsdom
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { renderBrandTemplate } from '../../brand-build'
import { createBrand, hafaClassBrand, neutralHostnames, publicBrand, publicBrandForHost } from './brand'
import { describe, expect, it } from 'vitest'

import { applySurface, hasInvitationTicket, invitationDestination, SURFACE_THEME_COLORS, surfaceForPath } from './brand'

const indexHtml = renderBrandTemplate(readFileSync(resolve(__dirname, '../../index.html'), 'utf8'), createBrand())

const PATHS: Array<[string, 'public' | 'app']> = [
  ['/', 'public'],
  ['/sign-in', 'public'],
  ['/sign-in/factor-one', 'public'],
  ['/sign-up', 'public'],
  ['/courses', 'public'],
  ['/privacy', 'public'],
  ['/terms', 'public'],
  ['/account-deletion', 'public'],
  ['/support', 'public'],
  ['/support/', 'public'],
  ['/support/extra', 'app'],
  ['/support-old', 'app'],
  ['/dashboard', 'app'],
  ['/materials', 'app'],
  ['/sign-insurance', 'app'],
  ['/admin', 'app'],
  ['/messages/dm/3', 'app'],
]

describe('surfaces', () => {
  it.each(PATHS)('%s uses the %s surface', (path, surface) => {
    expect(surfaceForPath(path)).toBe(surface)
  })

  it('index.html boot script classifies routes exactly like surfaceForPath', () => {
    const source = indexHtml.match(/var PUBLIC_SURFACE = (\/.+\/);/)?.[1]
    expect(source).toBeTruthy()
    const pattern = new Function(`return ${source}`)() as RegExp
    for (const [path, surface] of PATHS) {
      expect(pattern.test(path) ? 'public' : 'app', path).toBe(surface)
    }
  })

  it('sets data-surface and the theme-color meta for the status bar, per theme', () => {
    document.documentElement.dataset.theme = 'light'
    applySurface('/sign-in')
    expect(document.documentElement.dataset.surface).toBe('public')
    expect(document.querySelector('meta[name="theme-color"]')?.getAttribute('content')).toBe(SURFACE_THEME_COLORS.public.light)
    applySurface('/dashboard')
    expect(document.documentElement.dataset.surface).toBe('app')
    expect(document.querySelectorAll('meta[name="theme-color"]')).toHaveLength(1)
    expect(document.querySelector('meta[name="theme-color"]')?.getAttribute('content')).toBe('#ffffff')
    document.documentElement.dataset.theme = 'dark'
    applySurface('/dashboard')
    expect(document.querySelector('meta[name="theme-color"]')?.getAttribute('content')).toBe('#151a22')
    applySurface('/sign-in')
    expect(document.querySelector('meta[name="theme-color"]')?.getAttribute('content')).toBe(SURFACE_THEME_COLORS.public.dark)
    delete document.documentElement.dataset.theme
  })

  it('matches the CSG site cream on public surfaces', () => {
    expect(SURFACE_THEME_COLORS.public.light).toBe('#faf7f0')
    expect(indexHtml).toContain("isPublic ? (dark ? '#11100d' : '#faf7f0') : (dark ? '#151a22' : '#ffffff')")
  })

  it('uses the Hafa Class surface on Support and restores the host brand on navigation', () => {
    applySurface('/support')
    expect(document.documentElement.dataset.publicBrand).toBe('hafa-class')
    expect(document.querySelector('meta[name="theme-color"]')?.getAttribute('content')).toBe('#f4f7fa')
    applySurface('/privacy')
    expect(document.documentElement.dataset.publicBrand).toBeUndefined()
    expect(document.querySelector('meta[name="theme-color"]')?.getAttribute('content')).toBe(SURFACE_THEME_COLORS.public.light)
  })
})

describe('invitation links', () => {
  it('sends a sign-up ticket to the sign-up page with the query intact', () => {
    expect(invitationDestination('?__clerk_ticket=abc&__clerk_status=sign_up')).toBe('/sign-up?__clerk_ticket=abc&__clerk_status=sign_up')
  })

  it('sends returning users to sign-in', () => {
    expect(invitationDestination('?__clerk_ticket=abc&__clerk_status=sign_in')).toBe('/sign-in?__clerk_ticket=abc&__clerk_status=sign_in')
  })

  it('defaults to sign-up when the status is missing', () => {
    expect(invitationDestination('?__clerk_ticket=abc')).toBe('/sign-up?__clerk_ticket=abc')
  })

  it('treats an empty ticket as no invitation, everywhere', () => {
    expect(hasInvitationTicket('?__clerk_ticket=')).toBe(false)
    expect(invitationDestination('?__clerk_ticket=')).toBeNull()
    expect(hasInvitationTicket('?__clerk_ticket=abc')).toBe(true)
  })

  it('ignores ordinary visits', () => {
    expect(invitationDestination('')).toBeNull()
    expect(invitationDestination('?utm_source=csg-site')).toBeNull()
  })
})

describe('index.html', () => {
  it('uses the one product name in title and meta', () => {
    const { productName } = hafaClassBrand
    const parsed = new DOMParser().parseFromString(indexHtml, 'text/html')
    expect(parsed.title).toBe(productName)
    for (const selector of ['[name="title"]', '[property="og:title"]', '[name="twitter:title"]', '[name="apple-mobile-web-app-title"]']) {
      expect(parsed.querySelector(selector)?.getAttribute('content')).toBe(productName)
    }
    for (const selector of ['[name="description"]', '[property="og:description"]', '[name="twitter:description"]', '[property="og:image:alt"]', '[name="twitter:image:alt"]']) {
      expect(parsed.querySelector(selector)?.getAttribute('content')).toContain(productName)
    }
    expect(parsed.querySelector('link[rel="canonical"]')?.getAttribute('href')).toBe('https://learn.codeschoolofguam.com/')
    expect(parsed.querySelector('link[rel="icon"]')?.getAttribute('href')).toBe('/hafa-class/favicon.ico')
    expect(indexHtml).toContain('viewport-fit=cover')
    expect(indexHtml).toContain('apple-mobile-web-app-status-bar-style" content="default"')
  })

  it.each(['manifest.json', 'hafa-class/manifest.json'])('builds %s with the platform name and real icon files', (path) => {
    const manifest = JSON.parse(renderBrandTemplate(readFileSync(resolve(__dirname, '../../brand-public', path), 'utf8'), createBrand(), 'json'))
    expect(manifest).toMatchObject({ name: hafaClassBrand.productName, short_name: hafaClassBrand.productName, start_url: '/dashboard', scope: '/' })
    expect(manifest.icons.map((icon: { sizes: string }) => icon.sizes)).toEqual(['512x512', '192x192', '180x180'])
    for (const { src, sizes } of manifest.icons) {
      const png = readFileSync(resolve(__dirname, '../../public', '.' + src))
      expect(`${png.readUInt32BE(16)}x${png.readUInt32BE(20)}`).toBe(sizes)
    }
  })

  it.each(['offline.html', 'hafa-class/offline.html'])('uses the platform name on %s', (path) => {
    const offline = renderBrandTemplate(readFileSync(resolve(__dirname, '../../brand-public', path), 'utf8'), createBrand())
    expect(offline).toContain(`<title>Offline — ${hafaClassBrand.productName}</title>`)
  })

  it('renders a branded boot shell with a reload offer instead of a blank page', () => {
    expect(indexHtml).toMatch(/<div id="root">\s*<div id="boot-shell"/)
    expect(indexHtml).toContain('Reload')
    expect(indexHtml).toMatch(/setTimeout\([\s\S]*boot-slow[\s\S]*8000\)/)
  })
})

describe('first-load budget', () => {
  it('does not preload the display font (it delayed LCP on slow 3G)', () => {
    expect(indexHtml).not.toMatch(/rel\s*=\s*['"]?preload['"]?[\s\S]{0,200}newsreader|font\.rel = 'preload'/i)
  })
})

describe('public host branding', () => {
  it('keeps CSG, localhost, and unlisted hosts on the same deployment brand', () => {
    for (const host of ['learn.codeschoolofguam.com', 'localhost', 'preview.example.com', 'class.shimizu-technology.com.example.com']) {
      expect(publicBrandForHost(host)).toBe(publicBrand)
    }
    expect(publicBrandForHost('CLASS.SHIMIZU-TECHNOLOGY.COM')).toBe(hafaClassBrand)
    expect(neutralHostnames('localhost, preview.example.com learn.codeschoolofguam.com https://invalid.test'))
      .toEqual(['class.shimizu-technology.com', 'localhost', 'preview.example.com'])
  })

  it('preserves CSG school support and uses a routed address for platform privacy questions', () => {
    expect(publicBrand.supportEmail).toBe('codeschoolofguam@gmail.com')
    expect(publicBrand.privacyEmail).toBe('support@shimizu-technology.com')
    expect(hafaClassBrand.privacyEmail).toBe(hafaClassBrand.supportEmail)
    expect(createBrand({ VITE_PRIVACY_EMAIL: 'shimizutechnology@gmail.com' }).privacyEmail).toBe(publicBrand.privacyEmail)
    expect(createBrand({ VITE_PRIVACY_EMAIL: 'privacy@example.com' }).privacyEmail).toBe('privacy@example.com')
  })

  it.each([
    ['public/favicon.ico', '06b2db6149ecc947916f34d798664769c47024077c9916575277685152ab7475'],
    ['public/favicon-32x32.png', '02c1aa999c6926b192ab78be6487878d556f8fc8130839ec4d050cd54b97330a'],
    ['public/favicon-16x16.png', 'b393972da1bc14fab1ba8d6306ba46d09a9d40d0b51491eb9a2a82857152a9cb'],
    ['public/icon-180x180.png', 'eb7dde2a11b0799d47edb77ed5d6c0201de7d3fe65dd8e4d2f99e7494f651d9e'],
    ['public/icon-192x192.png', '69614967ba68797aaa1495daf38d7183d74168a6be18386ddf014c164e439d09'],
    ['public/icon-512x512.png', 'eedc183d09fb2880f1b8a0cd73c1c2c0ec88d5d007b6d9caef2e32199bad8f25'],
  ])('keeps %s byte-identical to the CSG build at 66994c70', (filename, sha) => {
    const file = readFileSync(resolve(__dirname, '../../', filename))
    const content = filename.startsWith('brand-public/')
      ? renderBrandTemplate(file.toString(), createBrand(), filename.endsWith('.json') ? 'json' : 'html') : file
    expect(createHash('sha256').update(content).digest('hex')).toBe(sha)
  })
})
