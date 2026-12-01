// 官网交互与动效。动效全部用 transform / opacity / clip-path，不做发光；系统开了「减少动态效果」时只保留最终状态。
import { gsap } from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import { renderReleases, fmtSize, fmtDate, assetUrl, type Release, type RenderStrings } from './render';

gsap.registerPlugin(ScrollTrigger);

const $ = <T extends Element = HTMLElement>(s: string, root: ParentNode = document) => root.querySelector<T>(s);
const $$ = <T extends Element = HTMLElement>(s: string, root: ParentNode = document) =>
  Array.from(root.querySelectorAll<T>(s));
const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
const finePointer = matchMedia('(pointer: fine)').matches;
const S = JSON.parse($('#ls-strings')?.textContent || '{}') as RenderStrings & Record<string, any>;
const fill = (s: string, v: Record<string, string | number>) => s.replace(/\{(\w+)\}/g, (_, k) => String(v[k] ?? ''));

// ------------------------------------------------------------------ 导航、外观、语言、进度条

const nav = $('#nav');
const onScroll = () => nav?.classList.toggle('scrolled', scrollY > 8);
addEventListener('scroll', onScroll, { passive: true });
onScroll();

$('.theme-btn')?.addEventListener('click', () => {
  const root = document.documentElement;
  const order = ['system', 'light', 'dark'];
  const next = order[(order.indexOf(root.dataset.themePref || 'system') + 1) % order.length];
  root.dataset.themePref = next;
  if (next === 'system') root.removeAttribute('data-theme');
  else root.setAttribute('data-theme', next);
  try {
    localStorage.setItem('ls-theme', next);
  } catch {}
});

const lang = $('.lang');
const langBtn = $('.lang-btn');
langBtn?.addEventListener('click', (e) => {
  e.stopPropagation();
  const open = !lang!.classList.contains('open');
  lang!.classList.toggle('open', open);
  langBtn.setAttribute('aria-expanded', String(open));
});
document.addEventListener('click', () => {
  lang?.classList.remove('open');
  langBtn?.setAttribute('aria-expanded', 'false');
});
$$<HTMLAnchorElement>('.lang-menu a').forEach((a) =>
  a.addEventListener('click', () => {
    try {
      localStorage.setItem('ls-lang', a.dataset.lang ?? '');
    } catch {}
  }),
);
const menuBtn = $('.menu-btn');
menuBtn?.addEventListener('click', () => {
  const open = !nav!.classList.contains('menu-open');
  nav!.classList.toggle('menu-open', open);
  menuBtn.setAttribute('aria-expanded', String(open));
});
$$('#nav-links a').forEach((a) => a.addEventListener('click', () => nav?.classList.remove('menu-open')));

if (!reduce) {
  gsap.to('.progress', {
    scaleX: 1,
    ease: 'none',
    scrollTrigger: { trigger: document.documentElement, start: 'top top', end: 'bottom bottom', scrub: 0.2 },
  });
}

// ------------------------------------------------------------------ 十字准星（首屏里跟着鼠标，标注像素坐标）

const hero = $('.hero');
const ch = $('.crosshair');
if (hero && ch && finePointer && !reduce) {
  const x = $('.ch-x', ch)!,
    y = $('.ch-y', ch)!,
    tag = $('.ch-tag', ch)!;
  let px = 0,
    py = 0,
    queued = false;
  const draw = () => {
    queued = false;
    x.style.transform = `translateY(${py}px)`;
    y.style.transform = `translateX(${px}px)`;
    const dpr = devicePixelRatio || 1;
    tag.textContent = `${Math.round(px * dpr)}, ${Math.round((py + scrollY) * dpr)}`;
    const tw = tag.offsetWidth;
    const tx = px + 14 + tw > innerWidth ? px - tw - 10 : px + 12;
    tag.style.transform = `translate(${tx}px, ${py + 12}px)`;
  };
  hero.addEventListener('pointermove', (e) => {
    px = e.clientX;
    py = e.clientY;
    ch.classList.add('on');
    if (!queued) {
      queued = true;
      requestAnimationFrame(draw);
    }
  });
  hero.addEventListener('pointerleave', () => ch.classList.remove('on'));
  // 舞台、按钮上不显示，免得挡住
  $$('.hero a, .hero button, .screen').forEach((el) => {
    el.addEventListener('pointerenter', () => ch.classList.remove('on'));
    el.addEventListener('pointerleave', () => ch.classList.add('on'));
  });
}

// ------------------------------------------------------------------ 章节标题的选区框（拉开 + 尺寸标签数字滚动）

const selIO = new IntersectionObserver(
  (entries) => {
    for (const en of entries) {
      if (!en.isIntersecting) continue;
      const el = en.target as HTMLElement;
      selIO.unobserve(el);
      const tag = $('.sel-tag', el);
      const r = el.getBoundingClientRect();
      const dpr = Math.max(1, Math.round(devicePixelRatio || 1));
      const W = Math.round((r.width + 28) * dpr),
        H = Math.round((r.height + 20) * dpr);
      el.classList.add('sel-on');
      if (!tag) continue;
      if (reduce) {
        tag.textContent = `${W} × ${H}`;
        continue;
      }
      const o = { w: 0, h: 0 };
      gsap.to(o, {
        w: W,
        h: H,
        duration: 0.9,
        ease: 'power3.out',
        onUpdate: () => (tag.textContent = `${Math.round(o.w)} × ${Math.round(o.h)}`),
      });
    }
  },
  { threshold: 0.6 },
);
$$('[data-sel]').forEach((el) => selIO.observe(el));

// ------------------------------------------------------------------ 进场

if (!reduce) {
  ScrollTrigger.batch('.reveal', {
    start: 'top 88%',
    once: true,
    onEnter: (els) => gsap.to(els, { opacity: 1, y: 0, duration: 0.8, ease: 'power3.out', stagger: 0.07 }),
  });
  // 首屏标题逐行升起
  gsap.from('.hero h1 .line > span', { yPercent: 108, duration: 1.1, ease: 'expo.out', stagger: 0.1, delay: 0.05 });
  gsap.from('.eyebrow, .hero-sub, .hero-cta, .hero-meta', {
    opacity: 0,
    y: 16,
    duration: 0.9,
    ease: 'power3.out',
    stagger: 0.08,
    delay: 0.35,
  });
  gsap.from('.stage-wrap', { opacity: 0, y: 40, duration: 1.2, ease: 'power3.out', delay: 0.55 });
}

// 数字从 0 滚到目标值
$$('[data-count]').forEach((el) => {
  const target = Number(el.dataset.count);
  if (!isFinite(target) || reduce) return;
  const o = { v: 0 };
  el.textContent = '0';
  ScrollTrigger.create({
    trigger: el,
    start: 'top 90%',
    once: true,
    onEnter: () =>
      gsap.to(o, { v: target, duration: 1.2, ease: 'power2.out', onUpdate: () => (el.textContent = String(Math.round(o.v))) }),
  });
});

// ------------------------------------------------------------------ 首屏舞台：真实截图三帧 + SVG 叠层动画

const stage = $('#stage');
if (stage) {
  const svg = $<SVGSVGElement>('svg.overlay', stage)!;
  const selG = $<SVGGElement>('.ov-sel', svg)!;
  const rect = $<SVGRectElement>('.ov-rect', svg)!;
  const handles = $$<SVGRectElement>('.ov-handles rect', svg);
  const click = $<SVGGElement>('.ov-click', svg)!;
  const ring = $<SVGCircleElement>('circle', click)!;
  const cursor = $<SVGGElement>('.ov-cursor', svg)!;
  const steps = $$<HTMLLIElement>('.steps li', stage);
  let tl: gsap.core.Timeline | null = null;
  let platform = 'mac';

  const placeHandles = () => {
    const x = +rect.getAttribute('x')!,
      y = +rect.getAttribute('y')!,
      w = +rect.getAttribute('width')!,
      h = +rect.getAttribute('height')!;
    const pts = [
      [x, y], [x + w / 2, y], [x + w, y], [x + w, y + h / 2],
      [x + w, y + h], [x + w / 2, y + h], [x, y + h], [x, y + h / 2],
    ];
    handles.forEach((hd, i) => hd.setAttribute('transform', `translate(${pts[i][0]} ${pts[i][1]})`));
  };
  const setStep = (i: number, p: number) =>
    steps.forEach((s, k) => {
      s.classList.toggle('on', k === i);
      s.style.setProperty('--p', String(k < i ? 1 : k === i ? p : 0));
    });

  const build = () => {
    tl?.kill();
    const set = $(`.frameset[data-set="${platform}"]`, stage)!;
    const fSel = $('.f-selected', set)!,
      fAnn = $('.f-annotated', set)!,
      toast = $('.toast-img', set)!;
    gsap.set([fSel, fAnn], { opacity: 0, clipPath: 'inset(0% 0% 0% 0%)' });
    gsap.set(toast, { opacity: 0, xPercent: -50, y: 16 });
    gsap.set(cursor, { x: 1010, y: 650, opacity: 1 });
    gsap.set(selG, { opacity: 0 });
    gsap.set(rect, { attr: { x: 240, y: 180, width: 600, height: 400 } });
    placeHandles();
    if (reduce) {
      gsap.set(fAnn, { opacity: 1 });
      gsap.set(cursor, { opacity: 0 });
      setStep(1, 1);
      return;
    }
    const ripple = (x: number, y: number) =>
      gsap
        .timeline()
        .set(click, { x, y, opacity: 1 })
        .fromTo(ring, { attr: { r: 3 } }, { attr: { r: 26 }, duration: 0.5, ease: 'power2.out' }, 0)
        .to(click, { opacity: 0, duration: 0.5, ease: 'power1.in' }, 0)
        .to(cursor, { scale: 0.86, duration: 0.08, yoyo: true, repeat: 1, transformOrigin: '0 0' }, 0);

    tl = gsap.timeline({ repeat: -1, repeatDelay: 0.4, defaults: { ease: 'power2.inOut' } });
    // 第一步：移到窗口上单击选中，再拖左上角控制点微调
    tl.addLabel('s0')
      .to(cursor, { x: 400, y: 300, duration: 1.0 }, 0.3)
      .add(ripple(400, 300), '>-0.02')
      .set(selG, { opacity: 1 }, '<')
      .to(cursor, { x: 240, y: 180, duration: 0.6 }, '>0.15')
      .to(cursor, { x: 200, y: 150, duration: 0.7 }, '>0.1')
      .to(rect, { attr: { x: 200, y: 150, width: 640, height: 400 }, duration: 0.7, onUpdate: placeHandles }, '<')
      .to(fSel, { opacity: 1, duration: 0.45, ease: 'power1.out' }, '<0.25')
      .to(selG, { opacity: 0, duration: 0.3 }, '>0.15')
      // 第二步：点矩形工具，在选区里一路画过去（标注帧从左往右擦出来）
      .addLabel('s1', '>0.2')
      .to(cursor, { x: 178, y: 578, duration: 0.6 }, 's1')
      .add(ripple(178, 578), '>-0.02')
      .to(cursor, { x: 226, y: 330, duration: 0.55 }, '>0.1')
      .set(fAnn, { opacity: 1, clipPath: 'inset(0% 84.4% 0% 15.6%)' }, '>')
      .to(fAnn, { clipPath: 'inset(0% 34.4% 0% 15.6%)', duration: 1.5, ease: 'power1.inOut' }, '>')
      .to(cursor, { keyframes: { x: [226, 420, 620, 830], y: [330, 470, 360, 450] }, duration: 1.5, ease: 'power1.inOut' }, '<')
      .set(fAnn, { clipPath: 'inset(0% 0% 0% 0%)' }, '>')
      // 第三步：点 ✓ 完成，「已复制到剪贴板」
      .addLabel('s2', '>0.15')
      .to(cursor, { x: 819, y: 578, duration: 0.55 }, 's2')
      .add(ripple(819, 578), '>-0.02')
      .to(toast, { opacity: 1, y: 0, duration: 0.35, ease: 'back.out(1.6)' }, '>0.05')
      .to(cursor, { x: 1010, y: 650, duration: 0.9 }, '<0.2')
      .to(toast, { opacity: 0, y: 8, duration: 0.3, ease: 'power1.in' }, '>1.0')
      .to([fSel, fAnn], { opacity: 0, duration: 0.6, ease: 'power1.inOut' }, '>0.2')
      .addLabel('end');
    const s0 = tl.labels.s0,
      s1 = tl.labels.s1,
      s2 = tl.labels.s2,
      end = tl.labels.end;
    tl.eventCallback('onUpdate', () => {
      const t = tl!.time();
      if (t < s1) setStep(0, (t - s0) / (s1 - s0));
      else if (t < s2) setStep(1, (t - s1) / (s2 - s1));
      else setStep(2, Math.min(1, (t - s2) / (end - s2)));
    });
  };

  const choose = (p: string) => {
    platform = p;
    stage.dataset.platform = p;
    $$('.frameset', stage).forEach((f) => (f.style.display = f.dataset.set === p ? '' : 'none'));
    $$('.seg button', stage).forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.platform === p)));
    build();
  };
  $$('.seg button', stage).forEach((b) => b.addEventListener('click', () => choose(b.dataset.platform!)));
  // Windows 访客默认看 Windows 的画面
  choose(/Windows/.test(navigator.userAgent) ? 'win' : 'mac');

  // 看不见时暂停，省电
  ScrollTrigger.create({
    trigger: stage,
    start: 'top bottom',
    end: 'bottom top',
    onToggle: (self) => (self.isActive ? tl?.play() : tl?.pause()),
  });
  if (!reduce) {
    // 往下滚时舞台从微微后仰转到正面
    gsap.fromTo(
      stage,
      { rotateX: 16, scale: 0.94 },
      {
        rotateX: 0,
        scale: 1,
        ease: 'none',
        scrollTrigger: { trigger: '.stage-wrap', start: 'top 95%', end: 'top 30%', scrub: 0.4 },
      },
    );
  }
}

// ------------------------------------------------------------------ 功能：左侧滚到哪一步，右侧就换成哪张卡片

const steps = $$('.story-step');
const cards = $$('.story-card');
if (steps.length && cards.length) {
  const mm = gsap.matchMedia();
  mm.add('(min-width: 961px)', () => {
    const activate = (i: number) => {
      steps.forEach((s, k) => s.classList.toggle('on', k === i));
      cards.forEach((c, k) => c.classList.toggle('on', k === i));
    };
    activate(0);
    const triggers = steps.map((s, i) =>
      ScrollTrigger.create({
        trigger: s,
        start: 'top 55%',
        end: 'bottom 55%',
        onToggle: (self) => self.isActive && activate(i),
      }),
    );
    const rail = reduce
      ? null
      : gsap.to('.story-rail i', {
          scaleY: 1,
          ease: 'none',
          scrollTrigger: { trigger: '.story-steps', start: 'top 55%', end: 'bottom 55%', scrub: 0.3 },
        });
    return () => {
      triggers.forEach((t) => t.kill());
      rail?.scrollTrigger?.kill();
    };
  });
}

// ------------------------------------------------------------------ 标注工具：悬停/点按切换样式面板截图；没人动时自动轮播

const toolBtns = $$<HTMLButtonElement>('.tool');
if (toolBtns.length) {
  const imgs = $$<HTMLImageElement>('[data-tool-img]');
  let idx = 0;
  let touched = false;
  const show = (k: string) => {
    toolBtns.forEach((b) => b.classList.toggle('on', b.dataset.tool === k));
    imgs.forEach((im) => im.classList.toggle('on', im.dataset.toolImg === k));
  };
  toolBtns.forEach((b, i) => {
    const go = () => {
      touched = true;
      idx = i;
      show(b.dataset.tool!);
    };
    b.addEventListener('pointerenter', go);
    b.addEventListener('focus', go);
    b.addEventListener('click', go);
  });
  if (!reduce) {
    let timer = 0;
    ScrollTrigger.create({
      trigger: '#tools',
      start: 'top 70%',
      end: 'bottom 20%',
      onToggle: (self) => {
        clearInterval(timer);
        if (self.isActive)
          timer = window.setInterval(() => {
            if (touched) return clearInterval(timer);
            idx = (idx + 1) % toolBtns.length;
            show(toolBtns[idx].dataset.tool!);
          }, 1800);
      },
    });
  }
}

// ------------------------------------------------------------------ 双端对照：拖动分界线；没拖过时跟着滚动扫过去

const cmp = $('#compare');
if (cmp) {
  let dragged = false;
  const setX = (pct: number) => {
    pct = Math.max(2, Math.min(98, pct));
    cmp.style.setProperty('--x', pct + '%');
    cmp.setAttribute('aria-valuenow', String(Math.round(pct)));
  };
  const fromEvent = (e: PointerEvent) => {
    const r = cmp.getBoundingClientRect();
    setX(((e.clientX - r.left) / r.width) * 100);
  };
  cmp.addEventListener('pointerdown', (e) => {
    dragged = true;
    cmp.setPointerCapture(e.pointerId);
    fromEvent(e);
  });
  cmp.addEventListener('pointermove', (e) => cmp.hasPointerCapture(e.pointerId) && fromEvent(e));
  cmp.addEventListener('keydown', (e) => {
    const cur = parseFloat(cmp.style.getPropertyValue('--x')) || 50;
    if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      dragged = true;
      setX(cur + (e.key === 'ArrowLeft' ? -4 : 4));
      e.preventDefault();
    }
  });
  if (!reduce) {
    ScrollTrigger.create({
      trigger: cmp,
      start: 'top 85%',
      end: 'bottom 25%',
      scrub: true,
      onUpdate: (self) => !dragged && setX(12 + 76 * self.progress),
    });
  }
}

// ------------------------------------------------------------------ 偏好设置长廊：桌面端固定住，竖向滚动变横向平移

const track = $('.gallery-track');
if (track && !reduce) {
  const mm = gsap.matchMedia();
  mm.add('(min-width: 961px)', () => {
    const dist = () => Math.max(0, track.scrollWidth - innerWidth);
    const tw = gsap.to(track, {
      x: () => -dist(),
      ease: 'none',
      scrollTrigger: {
        trigger: '.gallery-pin',
        start: 'center 52%',
        end: () => '+=' + dist(),
        pin: true,
        scrub: 0.5,
        invalidateOnRefresh: true,
      },
    });
    return () => tw.scrollTrigger?.kill();
  });
}

// ------------------------------------------------------------------ 下载：按访客系统推荐，SHA-256 一键复制

type Detected = { os: 'mac' | 'win' | 'other'; arch: 'x64' | 'x86' | 'arm64' };
async function detect(): Promise<Detected> {
  const ua = navigator.userAgent;
  const os: Detected['os'] = /Windows/.test(ua) ? 'win' : /Macintosh|Mac OS X/.test(ua) ? 'mac' : 'other';
  let arch: Detected['arch'] = 'x64';
  if (os === 'win') {
    if (/ARM64|aarch64/i.test(ua)) arch = 'arm64';
    else if (!/Win64|WOW64|x64|amd64/i.test(ua)) arch = 'x86';
    const uad = (navigator as any).userAgentData;
    if (uad?.getHighEntropyValues) {
      try {
        const v = await uad.getHighEntropyValues(['architecture', 'bitness']);
        arch = v.architecture === 'arm' ? 'arm64' : v.bitness === '32' ? 'x86' : 'x64';
      } catch {}
    }
  }
  return { os, arch };
}

detect().then(({ os, arch }) => {
  const key = os === 'mac' ? 'macos-dmg' : os === 'win' ? `windows-${arch}` : '';
  if (key) $(`[data-dl-card="${key}"]`)?.classList.add('rec');
  // Windows 访客：首屏主按钮换成 Windows（对应架构）
  if (os === 'win') {
    const p = $<HTMLAnchorElement>('[data-hero-primary]'),
      s = $<HTMLAnchorElement>('[data-hero-secondary]');
    if (p && s) {
      const pi = p.innerHTML;
      p.innerHTML = s.innerHTML;
      s.innerHTML = pi;
      p.dataset.dl = key;
      s.dataset.dl = 'macos-dmg';
      applyLinks();
    }
  }
});

$$<HTMLButtonElement>('.sha').forEach((b) =>
  b.addEventListener('click', async () => {
    const sha = b.dataset.sha;
    if (!sha) return;
    try {
      await navigator.clipboard.writeText(sha);
      const span = $('span', b)!;
      const old = span.textContent;
      span.textContent = S.copied;
      setTimeout(() => (span.textContent = old), 1400);
    } catch {}
  }),
);

// ------------------------------------------------------------------ 发布数据：页面里是构建时的一份，这里取最新的刷新一遍

let latestRelease: Release | null = null;
function applyLinks() {
  const r = latestRelease;
  if (!r) return;
  $$<HTMLAnchorElement>('a[data-dl]').forEach((a) => {
    const asset = r.assets?.[a.dataset.dl!];
    if (asset) a.href = assetUrl(S.releasesPath, r, asset);
  });
}
function applyRelease(list: Release[]) {
  const r = list[0];
  latestRelease = r;
  applyLinks();
  $$('[data-dl-card]').forEach((card) => {
    const a = r.assets?.[card.dataset.dlCard!];
    const size = $('[data-dl-size]', card);
    if (size) size.textContent = a ? fmtSize(a.size) : '';
    const sha = $<HTMLButtonElement>('.sha', card);
    if (sha && a?.sha256) {
      sha.hidden = false;
      sha.dataset.sha = a.sha256;
      $('span', sha)!.textContent = `SHA-256 ${a.sha256.slice(0, 12)}`;
    }
  });
  const mac = r.assets?.['macos-dmg'];
  const meta = $('[data-hero-meta]');
  if (meta && mac) meta.textContent = fill(S.meta, { version: r.version, size: fmtSize(mac.size) });
  const ver = $('[data-dl-ver]');
  if (ver)
    ver.innerHTML = `<div><b>${fill(S.latest, { version: r.version })}</b></div><div>${fill(S.released, {
      date: fmtDate(S.lang, r.publishedAt),
    })}</div>`;
  $$('[data-rel-list]').forEach((ol) => {
    const limit = Number(ol.dataset.limit) || 0;
    ol.innerHTML = '<span class="rel-fill" aria-hidden="true"></span>' + renderReleases(list, S, limit);
  });
  const count = $('[data-rel-count]');
  if (count) count.textContent = fill(count.dataset.tpl || '', { count: list.length });
  ScrollTrigger.refresh();
  bindReleaseFill();
}

let fillTween: gsap.core.Tween | null = null;
function bindReleaseFill() {
  fillTween?.scrollTrigger?.kill();
  fillTween?.kill();
  const ol = $('[data-rel-list]');
  const line = ol && $('.rel-fill', ol);
  if (!ol || !line || reduce) return;
  fillTween = gsap.to(line, {
    scaleY: 1,
    ease: 'none',
    scrollTrigger: { trigger: ol, start: 'top 70%', end: 'bottom 70%', scrub: 0.3 },
  });
}
bindReleaseFill();

fetch(`${S.releasesPath}index.json`, { cache: 'no-cache' })
  .then((r) => (r.ok ? r.json() : null))
  .then((idx) => {
    if (idx?.releases?.length) applyRelease(idx.releases as Release[]);
  })
  .catch(() => {});

// 图片加载完后布局会变，重新计算滚动触发点
addEventListener('load', () => ScrollTrigger.refresh());
