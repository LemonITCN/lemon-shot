// 构建时读一次发布索引（releases/index.json），写进页面作首屏数据；页面运行时再从同域地址刷新。
import { site } from '../../site.config';

export interface Asset {
  name: string;
  size: number;
  sha256: string;
  url?: string; // 老版本只在 GitHub 上时是完整地址；否则在 /releases/<版本>/<name>
}
export interface Release {
  version: string;
  tag: string;
  publishedAt: string;
  notes: Record<string, string[]>;
  assets: Record<string, Asset>;
}
export interface ReleaseIndex {
  latest: string;
  releases: Release[];
}

let cached: Promise<ReleaseIndex> | null = null;

export function loadReleases(): Promise<ReleaseIndex> {
  if (!cached) {
    cached = (async () => {
      try {
        const res = await fetch(site.releasesBuildSource + 'index.json', { signal: AbortSignal.timeout(15000) });
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        const data = (await res.json()) as ReleaseIndex;
        console.log(`[releases] 构建时取到 ${data.releases?.length ?? 0} 个版本`);
        return { latest: data.latest, releases: data.releases ?? [] };
      } catch (e) {
        console.warn(`[releases] 构建时取不到发布索引（页面运行时会再取）：${e}`);
        return { latest: '', releases: [] };
      }
    })();
  }
  return cached;
}

export function assetUrl(r: Release, a: Asset): string {
  return a.url || `${site.releasesPath}${r.version}/${a.name}`;
}
