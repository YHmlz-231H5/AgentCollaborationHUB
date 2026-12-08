import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// dev: vite 跑 5173，/api 代理到本地服务 8787
// build: 产物进 web/dist，由 server.mjs 直接托管
export default defineConfig({
  root: 'web',
  plugins: [react()],
  build: { outDir: 'dist', emptyOutDir: true },
  server: { port: 5173, strictPort: false, proxy: { '/api': 'http://127.0.0.1:8787' } },
});
