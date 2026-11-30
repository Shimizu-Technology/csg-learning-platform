// @vitest-environment jsdom
import { expect, it } from 'vitest'
import { applyThemeColor } from './themeColors'

it.each([
  ['', 'public', 'light', '#faf7f0'],
  ['', 'public', 'dark', '#11100d'],
  ['hafa-class', 'public', 'light', '#f4f7fa'],
  ['hafa-class', 'public', 'dark', '#101820'],
  ['hafa-class', 'app', 'light', '#ffffff'],
  ['hafa-class', 'app', 'dark', '#151a22'],
])('uses the proper browser color for host %s, surface %s and theme %s', (publicBrand, surface, theme, expected) => {
  const doc = document.implementation.createHTMLDocument()
  Object.assign(doc.documentElement.dataset, { publicBrand, surface, theme })
  applyThemeColor(doc)
  applyThemeColor(doc)
  expect(doc.querySelectorAll('meta[name="theme-color"]')).toHaveLength(1)
  expect(doc.querySelector('meta[name="theme-color"]')?.getAttribute('content')).toBe(expected)
})
