import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'

process.env.VITE_CLERK_PUBLISHABLE_KEY = 'pk_test_observer_fixture'
process.env.VITE_API_URL = 'http://127.0.0.1:4189'
const server = await createServer({
  resolve: {
    alias: { '@clerk/clerk-react': fileURLToPath(new URL('./clerk.mock.ts', import.meta.url)) },
  },
  server: { host: '127.0.0.1', port: 4189, strictPort: true },
})
await server.listen()
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.once(signal, async () => { await server.close(); process.exit(0) })
}
