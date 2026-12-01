// 语言注册表：页面按 locale 取文案与网址前缀。
import { site, type Locale } from '../../site.config';
import zh from './zh-Hans';
import en from './en';
import type { Dict } from './zh-Hans';

const dicts: Record<string, Dict> = { 'zh-Hans': zh, en };

export function getLocale(prefix: string | undefined): Locale {
  return site.locales.find((l) => l.prefix === (prefix ?? '')) ?? site.locales[0];
}

export function t(locale: Locale): Dict {
  return dicts[locale.code] ?? dicts[site.defaultLocale];
}

/** 站内地址：path 以 / 开头（如 '/changelog/'），按语言加前缀。 */
export function href(locale: Locale, path = '/'): string {
  return locale.prefix ? `/${locale.prefix}${path}` : path;
}

/** 填占位符 {name}。 */
export function fill(s: string, vars: Record<string, string | number>): string {
  return s.replace(/\{(\w+)\}/g, (_, k) => String(vars[k] ?? ''));
}

/** getStaticPaths：每个语言一份页面（默认语言在根目录）。 */
export function localePaths() {
  return site.locales.map((l) => ({ params: { locale: l.prefix || undefined } }));
}

export type { Dict };
