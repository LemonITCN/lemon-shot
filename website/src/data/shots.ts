// 真实界面截图（scripts/import-shots.py 从两端 --selftest 渲染导入）。按平台、语言取，缺的语言退回 zh-Hans、缺的平台退回 mac。
import type { ImageMetadata } from 'astro';

const files = import.meta.glob<ImageMetadata>('../assets/shots/*/*/*.webp', { eager: true, import: 'default' });

export type Platform = 'mac' | 'win';

export function shot(platform: Platform, lang: string, name: string): ImageMetadata {
  const tries = [
    `${platform}/${lang}/${name}`,
    `${platform}/zh-Hans/${name}`,
    `mac/${lang}/${name}`,
    `mac/zh-Hans/${name}`,
  ];
  for (const k of tries) {
    const f = files[`../assets/shots/${k}.webp`];
    if (f) return f;
  }
  throw new Error(`缺少截图：${name}`);
}

export function hasShot(platform: Platform, lang: string, name: string): boolean {
  try {
    shot(platform, lang, name);
    return true;
  } catch {
    return false;
  }
}
