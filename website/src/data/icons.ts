// 图标与 App 用同一份：lemon-shot-core/resources/icons.json（Lucide，24 网格、描边 2、圆头圆角）。
import data from '../../../lemon-shot-core/resources/icons.json';

const icons = (data as { icons: Record<string, { d: string }> }).icons;

// App 里没有、官网要用的几个（同样是 Lucide 路径）
const extra: Record<string, string> = {
  'arrow-right': 'M5 12h14 M12 5l7 7-7 7',
  'chevron-right': 'M9 18l6-6-6-6',
  'chevrons-left-right': 'M9 7l-5 5 5 5 M15 7l5 5-5 5',
  sun: 'M12 8a4 4 0 1 0 0 8a4 4 0 1 0 0-8 M12 2v2 M12 20v2 M4.93 4.93l1.41 1.41 M17.66 17.66l1.41 1.41 M2 12h2 M20 12h2 M6.34 17.66l-1.41 1.41 M19.07 4.93l-1.41 1.41',
  moon: 'M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z',
  'sun-moon': 'M12 8a2.83 2.83 0 0 0 4 4 4 4 0 1 1-4-4 M12 2v2 M12 20v2 M4.9 4.9l1.4 1.4 M17.7 17.7l1.4 1.4 M2 12h2 M20 12h2 M6.3 17.7l-1.4 1.4 M19.1 4.9l-1.4 1.4',
  menu: 'M4 6h16 M4 12h16 M4 18h16',
  github:
    'M15 22v-4a4.8 4.8 0 0 0-1-3.5c3 0 6-2 6-5.5.08-1.25-.27-2.48-1-3.5.28-1.15.28-2.35 0-3.5 0 0-1 0-3 1.5-2.64-.5-5.36-.5-8 0C6 2 5 2 5 2c-.3 1.15-.3 2.35 0 3.5A5.403 5.403 0 0 0 4 9c0 3.5 3 5.5 6 5.5-.39.49-.68 1.05-.85 1.65-.17.6-.22 1.23-.15 1.85v4 M9 18c-4.51 2-5-2-7-2',
  apple:
    'M12 20.94c1.5 0 2.75 1.06 4 1.06 3 0 6-8 6-12.22A4.91 4.91 0 0 0 17 5c-2.22 0-4 1.44-5 2-1-.56-2.78-2-5-2a4.9 4.9 0 0 0-5 4.78C2 14 5 22 8 22c1.25 0 2.5-1.06 4-1.06Z M10 2c1 .5 2 2 2 5',
  windows: 'M3 5.5l7.5-1v7H3z M12 4.3L21 3v8.5h-9z M3 12.5h7.5v7L3 18.5z M12 12.5h9V21l-9-1.3z',
};

export function iconPath(name: string): string {
  return extra[name] ?? icons[name]?.d ?? '';
}
