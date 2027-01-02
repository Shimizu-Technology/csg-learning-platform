import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import { copySharedRuntimes } from './src/runtime/runtimeAssets'

export default defineConfig({
  plugins: [copySharedRuntimes(), react()],
  build: {
    outDir: 'dist-runtime-test',
    rollupOptions: {
      input: {
        'runtime-test': 'runtime-test.html',
      },
    },
  },
})
