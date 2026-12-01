// 官网配置：换产品时只改这个文件、src/i18n/ 下的文案和 src/assets/shots/ 下的截图。
// 颜色主题在 theme 里，页面全部按 CSS 变量取色。

export interface Locale {
  code: string; // 文案字典的键，与客户端语言代码一致：zh-Hans、en……
  prefix: string; // 网址前缀：'' 为根目录，'en' 为 /en/
  htmlLang: string; // <html lang>
  label: string; // 语言菜单里显示的名字（用该语言自己写）
  match: string[]; // 浏览器语言以这些开头时自动切到这个语言（只在用户没手动选过时）
}

export interface PlatformAsset {
  key: string; // 对应 releases/index.json 里 assets 的键
  os: 'mac' | 'win';
  arch?: 'x64' | 'x86' | 'arm64';
}

export const site = {
  product: 'LemonShot',
  origin: 'https://lemon-shot.lemonit.cn',
  repo: 'https://github.com/LemonITCN/lemon-shot',
  license: 'https://github.com/LemonITCN/lemon-shot/blob/main/LICENSE',
  company: 'LemonIT.CN',
  companyUrl: 'https://lemonit.cn',
  icp: '', // ICP 备案号，例如「京ICP备xxxxxxxx号」；填了页脚才显示
  // 发布数据：页面运行时读同域的 /releases/index.json（CI 每次发版写入 COS）；构建时也读一份写进页面，
  // 没有 JS 或接口暂时不通时照样有版本号和更新记录
  releasesPath: '/releases/',
  releasesBuildSource:
    process.env.RELEASES_SOURCE ?? 'https://lemon-shot-portal-1255447022.cos.ap-beijing.myqcloud.com/releases/',
  githubReleases: 'https://github.com/LemonITCN/lemon-shot/releases',
  theme: {
    accent: '#2F6BFF', // 主色：与 App 的选区、按钮同色
    accentDark: '#5B8CFF',
    lemon: '#FFD83A', // 辅色：图标的柠檬黄
    leaf: '#36C759', // 辅色：图标的叶子绿
  },
  downloads: [
    { key: 'macos-dmg', os: 'mac' },
    { key: 'windows-x64', os: 'win', arch: 'x64' },
    { key: 'windows-arm64', os: 'win', arch: 'arm64' },
    { key: 'windows-x86', os: 'win', arch: 'x86' },
  ] as PlatformAsset[],
  locales: [
    { code: 'zh-Hans', prefix: '', htmlLang: 'zh-CN', label: '简体中文', match: ['zh'] },
    { code: 'en', prefix: 'en', htmlLang: 'en', label: 'English', match: ['en'] },
  ] as Locale[],
  defaultLocale: 'zh-Hans',
};

export type Site = typeof site;
