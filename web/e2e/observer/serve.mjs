import { createServer as createHttpServer } from 'node:http'
import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'

process.env.VITE_CLERK_PUBLISHABLE_KEY = 'pk_test_observer_fixture'
const port = Number(process.env.MOCK_E2E_PORT ?? 4189)
process.env.VITE_API_URL = `http://127.0.0.1:${port}`
const server = await createServer({
  resolve: {
    alias: { '@clerk/clerk-react': fileURLToPath(new URL('./clerk.mock.ts', import.meta.url)) },
  },
  server: { host: '127.0.0.1', port, strictPort: true },
})
// Deliver the fixture over HTTP. Intercepting the attachment response in
// Playwright can interfere with the browser's own download handling.
const archiveServer = process.env.MOCK_ARCHIVE_PORT ? createHttpServer((request, response) => {
  if (request.url !== '/my-work.zip?signature=fresh') {
    response.writeHead(404).end()
    return
  }
  response.writeHead(200, {
    'Content-Type': 'application/zip',
    'Content-Disposition': 'attachment; filename="my-work.zip"',
  }).end(Buffer.concat([Buffer.from('504b0506', 'hex'), Buffer.alloc(18)]))
}) : null
if (archiveServer) {
  await new Promise((resolve, reject) => {
    archiveServer.once('error', reject)
    archiveServer.listen(Number(process.env.MOCK_ARCHIVE_PORT), '127.0.0.1', resolve)
  })
}
await server.listen()
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.once(signal, async () => { archiveServer?.close(); await server.close(); process.exit(0) })
}
