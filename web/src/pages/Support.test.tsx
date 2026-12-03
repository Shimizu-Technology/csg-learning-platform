// @vitest-environment jsdom
import { renderToStaticMarkup } from 'react-dom/server'
import { MemoryRouter } from 'react-router-dom'
import { expect, it } from 'vitest'
import { SupportPage } from './Support'

it('shows the platform support contact and public policy links', () => {
  const html = renderToStaticMarkup(<MemoryRouter initialEntries={['/support']}><SupportPage /></MemoryRouter>)
  const page = new DOMParser().parseFromString(html, 'text/html')

  expect(page.querySelector('h1')?.textContent).toBe('Hafa Class support')
  expect(page.querySelector('a[aria-label="Hafa Class home"]')?.textContent).toContain('by Shimizu Technology')
  expect(page.querySelector('a[href="mailto:support@shimizu-technology.com"]')?.textContent).toBe('support@shimizu-technology.com')
  expect(page.querySelector('main a[href="/account-deletion"]')?.textContent).toBe('Account deletion')
  expect(page.querySelector('footer a[href="/privacy"]')?.textContent).toBe('Privacy')
  expect(page.querySelector('footer a[href="/terms"]')?.textContent).toBe('Terms')
  expect(page.querySelector('footer a[href="/support"]')?.textContent).toBe('Support')

  const mainText = page.querySelector('main')?.textContent ?? ''
  expect(mainText).toContain('You → Help & support')
  expect(mainText).toContain('Profile and settings → Help & support')
  expect(mainText).toContain('You → Preferences → Device notifications')
  expect(mainText).toContain('Profile and settings → Notifications')
  expect(mainText).toContain('You → Privacy & safety → Request account deletion')
  expect(mainText).toContain('Profile and settings → Privacy & safety → Request account deletion')
  expect(mainText).not.toContain('in Profile')
  expect(mainText).not.toContain('Privacy & account')

  const footerNav = page.querySelector('footer nav[aria-label="Footer"]')
  expect(footerNav?.className).toContain('flex-nowrap')
  expect(footerNav?.className).toContain('overflow-x-auto')
  for (const link of Array.from(footerNav?.querySelectorAll('a') ?? [])) {
    expect(link.className).toContain('min-h-11')
    expect(link.className).toContain('shrink-0')
    expect(link.className).toContain('whitespace-nowrap')
  }
  const themeGroup = page.querySelector('footer [role="group"][aria-label="Theme"]')
  expect(themeGroup?.className).toContain('flex-nowrap')
  expect(themeGroup?.className).toContain('shrink-0')
})
