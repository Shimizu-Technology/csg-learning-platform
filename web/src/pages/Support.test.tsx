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
})
