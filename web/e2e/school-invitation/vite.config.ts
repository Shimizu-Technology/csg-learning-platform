import { fileURLToPath } from 'node:url'
import { defineConfig, mergeConfig } from 'vite'
import appConfig from '../../vite.config'

export default defineConfig((env) => mergeConfig(appConfig(env), {
  define: {
    'import.meta.env.VITE_CLERK_PUBLISHABLE_KEY': JSON.stringify('pk_test_fake'),
    'import.meta.env.VITE_API_URL': JSON.stringify(''),
  },
  resolve: {
    alias: { '@clerk/clerk-react': fileURLToPath(new URL('./fake-clerk.tsx', import.meta.url)) },
  },
}))
