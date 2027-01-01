import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import type { Plugin } from 'vite'
import { createBrand, hafaClassBrand, neutralHostnames } from './src/lib/brand.ts'

type Brand = ReturnType<typeof createBrand>
const htmlEscape = (s: string) => s.replaceAll('&', '&amp;').replaceAll('"', '&quot;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
export function renderBrandTemplate(source: string, brand: Brand, kind = 'html', neutralHosts = neutralHostnames()): string {
  const replace = (text: string, escape: (s: string) => string) => text.replace(/%%(\w+)%%/g, (_, key: string) => escape(key === 'neutralHosts' ? neutralHosts.join(',') : key === 'platformName' ? hafaClassBrand.productName : brand[key as keyof Brand]))
  const jsonEscape = (s: string) => JSON.stringify(s).slice(1, -1).replaceAll('<', '\\u003c')
  if (kind === 'js') return replace(source, (s) => jsonEscape(s).replaceAll("'", "\\'"))
  if (kind === 'xml') return replace(source, (s) => htmlEscape(s).replaceAll("'", '&apos;'))
  if (kind === 'json') return replace(source, jsonEscape)
  if (kind === '_redirects') {
    for (const key of ['legacyAppUrl', 'appUrl'] as const) {
      const value = brand[key]
      if (!/^https:\/\/[^\s/?#@]+\/?$/.test(value)) throw new Error(`${key} must be an HTTPS origin for _redirects`)
    }
  }
  if (kind !== 'html') return replace(source, (s) => s)
  const opening = '<script type="application/ld+json">'
  return source.split(/(<script type="application\/ld\+json">[\s\S]*?<\/script>)/g).map((part) => {
    if (!part.startsWith(opening)) return replace(part, htmlEscape)
    const json = part.slice(opening.length, -'</script>'.length)
    const rendered = replace(json, jsonEscape)
    if (brand.areaServed || !json.includes('%%areaServed%%')) return `${opening}${rendered}</script>`

    const parsed = JSON.parse(rendered) as { areaServed?: unknown }
    delete parsed.areaServed
    const serialized = JSON.stringify(parsed, null, 2).replaceAll('<', '\\u003c').replaceAll('\n', '\n    ')
    return `${opening}\n    ${serialized}\n    </script>`
  }).join('')
}
export function schoolBrandPlugin(env: Record<string, string>): Plugin {
  const brand = createBrand(env)
  const neutralHosts = neutralHostnames(env.VITE_NEUTRAL_HOSTS)
  const dir = resolve(__dirname, 'brand-public')
  const files = execFileSync('git', ['ls-files', '--', 'brand-public'], { cwd: resolve(dir, '..'), encoding: 'utf8' }).trim().split('\n').filter(Boolean).map((path) => path.slice('brand-public/'.length)).filter((name) => !name.split('/').some((part) => part.startsWith('.')))
  const render = (name: string) => renderBrandTemplate(readFileSync(resolve(dir, name), 'utf8'), brand, name.split('.').pop(), neutralHosts)
  return {
    name: 'school-brand',
    transformIndexHtml: { order: 'pre', handler: (html) => renderBrandTemplate(html, brand, 'html', neutralHosts) },
    generateBundle() {
      for (const name of files) this.emitFile({ type: 'asset', fileName: name, source: render(name) })
    },
    configureServer(server) {
      server.middlewares.use((req, res, next) => {
        const name = req.url?.split('?')[0].slice(1)
        if (name === 'watch' || name === 'watch/') req.url = '/watch.html'
        if (!name || !files.includes(name)) return next()
        const types: Record<string, string> = { json: 'application/json', js: 'text/javascript', html: 'text/html', xml: 'application/xml', txt: 'text/plain' }
        res.setHeader('Content-Type', types[name.split('.').pop() || ''] || 'text/plain')
        res.end(render(name))
      })
    },
  }
}
