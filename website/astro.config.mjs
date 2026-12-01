import { defineConfig } from 'astro/config';

// 本机开发时 /releases/ 转到 COS 桶（线上同域，由 CDN 提供）
const releasesProxy = process.env.RELEASES_PROXY ?? 'https://lemon-shot-portal-1255447022.cos.ap-beijing.myqcloud.com';

export default defineConfig({
  site: 'https://lemon-shot.lemonit.cn',
  trailingSlash: 'ignore',
  build: { format: 'directory' },
  compressHTML: true,
  devToolbar: { enabled: false },
  vite: {
    server: {
      fs: { allow: ['..'] }, // 图标直接读 ../lemon-shot-core/resources/icons.json，与 App 同一份
      proxy: { '/releases': { target: releasesProxy, changeOrigin: true } },
    },
  },
});
