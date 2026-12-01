// 更新记录与下载信息的渲染：构建时（Astro）和浏览器里（拿到最新索引后刷新）用同一份，保证两边一模一样。
import { iconPath } from '../data/icons';

export interface Asset { name: string; size: number; sha256: string; url?: string }
export interface Release {
  version: string;
  tag: string;
  publishedAt: string;
  notes: Record<string, string[]>;
  assets: Record<string, Asset>;
}

export interface RenderStrings {
  lang: string; // zh-Hans / en
  latestTag: string;
  platforms: Record<string, { name: string }>;
  releasesPath: string;
}

const esc = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);

export function fmtDate(lang: string, iso: string): string {
  const d = new Date(iso);
  if (isNaN(+d)) return '';
  if (lang.startsWith('zh')) return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  return d.toLocaleDateString('en-US', { year: 'numeric', month: 'short', day: 'numeric' });
}

export function fmtSize(bytes: number): string {
  if (!bytes) return '';
  return bytes >= 1 << 20 ? `${(bytes / (1 << 20)).toFixed(1)} MB` : `${Math.round(bytes / 1024)} KB`;
}

export function assetUrl(releasesPath: string, r: Release, a: Asset): string {
  return a.url || `${releasesPath}${r.version}/${a.name}`;
}

const icon = (name: string) =>
  `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${iconPath(name)}"/></svg>`;

const ORDER = ['macos-dmg', 'windows-x64', 'windows-arm64', 'windows-x86'];

export function notesOf(r: Release, lang: string): string[] {
  const n = r.notes?.[lang];
  return n && n.length ? n : r.notes?.['zh-Hans'] ?? [];
}

export function renderRelease(r: Release, s: RenderStrings, latest: boolean): string {
  const notes = notesOf(r, s.lang)
    .map((l) => `<li>${esc(l)}</li>`)
    .join('');
  const dl = ORDER.filter((k) => r.assets?.[k])
    .map((k) => {
      const a = r.assets[k];
      return `<a href="${esc(assetUrl(s.releasesPath, r, a))}" rel="nofollow">${icon('download')}${esc(s.platforms[k]?.name ?? k)}<small>${fmtSize(a.size)}</small></a>`;
    })
    .join('');
  const id = `v${r.version}`;
  return (
    `<li class="rel${latest ? ' latest' : ''}" id="${esc(id)}">` +
    `<div class="rel-top"><span class="rel-ver"><a href="#${esc(id)}">${esc(r.version)}</a></span>` +
    `<span class="rel-date">${fmtDate(s.lang, r.publishedAt)}</span>` +
    (latest ? `<span class="rel-tag">${esc(s.latestTag)}</span>` : '') +
    `</div>` +
    (notes ? `<ul class="notes">${notes}</ul>` : '') +
    (dl ? `<div class="rel-dl">${dl}</div>` : '') +
    `</li>`
  );
}

export function renderReleases(list: Release[], s: RenderStrings, limit = 0): string {
  const items = limit ? list.slice(0, limit) : list;
  return items.map((r, i) => renderRelease(r, s, i === 0)).join('');
}
