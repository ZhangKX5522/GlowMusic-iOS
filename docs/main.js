(() => {
  'use strict';

  const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const mobileMedia = window.matchMedia('(max-width: 833px)');

  /* ========================================================================
     1. Mobile Navigation Drawer
     ======================================================================== */
  const menuBtn = document.getElementById('mobileMenuBtn');
  const mobileDrawer = document.getElementById('mobileNavDrawer');
  if (menuBtn && mobileDrawer) {
    const closeDrawer = () => {
      mobileDrawer.classList.remove('open');
      mobileDrawer.setAttribute('aria-hidden', 'true');
      menuBtn.setAttribute('aria-expanded', 'false');
      document.body.style.overflow = '';
    };
    menuBtn.addEventListener('click', () => {
      const opening = !mobileDrawer.classList.contains('open');
      if (opening) {
        mobileDrawer.classList.add('open');
        mobileDrawer.setAttribute('aria-hidden', 'false');
        menuBtn.setAttribute('aria-expanded', 'true');
        document.body.style.overflow = 'hidden';
      } else {
        closeDrawer();
      }
    });
    mobileDrawer.querySelectorAll('a').forEach((link) => {
      link.addEventListener('click', closeDrawer);
    });
  }

  /* ========================================================================
     2. Scroll Reveal & Sub-Nav Active Spy
     ======================================================================== */
  const revealNodes = document.querySelectorAll('.reveal');
  if (!prefersReducedMotion && 'IntersectionObserver' in window) {
    const observer = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            entry.target.classList.add('in-view');
            observer.unobserve(entry.target);
          }
        });
      },
      { threshold: 0.12, rootMargin: '0px 0px -32px 0px' }
    );
    revealNodes.forEach((el) => observer.observe(el));
  } else {
    revealNodes.forEach((el) => el.classList.add('in-view'));
  }

  const subNavLinks = Array.from(document.querySelectorAll('#subNavLinks a'));
  const observedSections = subNavLinks
    .map((a) => document.querySelector(a.getAttribute('href')))
    .filter(Boolean);

  if ('IntersectionObserver' in window && observedSections.length > 0) {
    const secObs = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            const id = '#' + entry.target.id;
            subNavLinks.forEach((link) => {
              link.classList.toggle('active', link.getAttribute('href') === id);
            });
          }
        });
      },
      { rootMargin: '-38% 0px -52% 0px' }
    );
    observedSections.forEach((s) => secObs.observe(s));
  }

  /* ========================================================================
     3. Hero Triptych Scroll-Driven Spread Choreography
     ======================================================================== */
  const spreadNodes = Array.from(document.querySelectorAll('[data-hero-spread]'));
  if (!prefersReducedMotion && spreadNodes.length > 0) {
    let spreadTicking = false;
    const updateHeroSpread = () => {
      spreadTicking = false;
      if (mobileMedia.matches) {
        spreadNodes.forEach((n) => {
          n.style.transform = '';
        });
        return;
      }
      const progress = Math.max(0, Math.min(1, (window.scrollY || 0) / 560));
      spreadNodes.forEach((node) => {
        const role = node.getAttribute('data-hero-spread');
        if (role === 'left') {
          node.style.transform = `translate3d(${(-progress * 18).toFixed(1)}px, ${(progress * 14).toFixed(1)}px, 0)`;
        } else if (role === 'right') {
          node.style.transform = `translate3d(${(progress * 18).toFixed(1)}px, ${(progress * 14).toFixed(1)}px, 0)`;
        } else {
          const scale = 1 + progress * 0.025;
          node.style.transform = `translate3d(0, ${(-progress * 14).toFixed(1)}px, 0) scale(${scale.toFixed(4)})`;
        }
      });
    };
    window.addEventListener(
      'scroll',
      () => {
        if (!spreadTicking) {
          spreadTicking = true;
          requestAnimationFrame(updateHeroSpread);
        }
      },
      { passive: true }
    );
    window.addEventListener('resize', updateHeroSpread, { passive: true });
  }

  /* ========================================================================
     4. Smart Viewport Playback for 60fps Looping Lyrics Video
     ======================================================================== */
  const demoVideo = document.getElementById('lyricsDemoVideo');
  if (demoVideo) {
    if (prefersReducedMotion) {
      demoVideo.removeAttribute('autoplay');
      demoVideo.pause();
    } else if ('IntersectionObserver' in window) {
      const videoObs = new IntersectionObserver(
        (entries) => {
          entries.forEach((entry) => {
            if (entry.isIntersecting) {
              const p = demoVideo.play();
              if (p && typeof p.catch === 'function') p.catch(() => {});
            } else {
              demoVideo.pause();
            }
          });
        },
        { threshold: 0.15 }
      );
      videoObs.observe(demoVideo);
    }
  }

  /* ========================================================================
     5. Interactive Multi-Source Bento Convergence Hub
     ======================================================================== */
  const sourcePills = Array.from(document.querySelectorAll('#sourceConfigurator .source-pill'));
  const activeCountEl = document.getElementById('activeSourceCount');
  const blockedCountEl = document.getElementById('blockedSourceCount');
  const summaryEl = document.getElementById('activeSourceSummary');

  const SOURCE_CATALOG = [
    { key: 'netease', label: '网易云音乐与播客', onMeta: '黑胶会员 · 默认主源', offMeta: '黑胶会员 · 默认主源' },
    { key: 'bilibili', label: '哔哩哔哩', onMeta: '大会员高码率 · 已开启', offMeta: '大会员高码率 · 按需开启' },
    { key: 'qq', label: 'QQ 音乐', onMeta: '绿钻无损 · 已开启', offMeta: '绿钻无损 · 按需开启' },
    { key: 'kugou', label: '酷狗概念版', onMeta: '概念版会员 · 已开启', offMeta: '概念版会员 · 按需开启' },
    { key: 'apple', label: 'Apple Music', onMeta: '全球曲库 · 已开启', offMeta: '全球曲库 · 按需开启' },
    { key: 'local', label: '本地无损', onMeta: 'FLAC / WAV · 离线核心', offMeta: 'FLAC / WAV · 离线核心' }
  ];

  const sourceState = {
    netease: true,
    bilibili: true,
    qq: false,
    kugou: false,
    apple: false,
    local: true
  };

  const renderBentoSources = () => {
    const activeLabels = [];
    let dormantCount = 0;

    SOURCE_CATALOG.forEach((item) => {
      const on = Boolean(sourceState[item.key]);
      if (on) activeLabels.push(item.label);
      else dormantCount += 1;

      const line = document.querySelector(`.conv-line[data-line="${item.key}"]`);
      if (line) line.classList.toggle('active', on);
    });

    if (activeCountEl) activeCountEl.textContent = String(activeLabels.length);
    if (blockedCountEl) blockedCountEl.textContent = String(dormantCount);
    if (summaryEl) {
      summaryEl.textContent = `已汇聚：${activeLabels.join(' · ')}`;
    }
  };

  sourcePills.forEach((pill) => {
    pill.addEventListener('click', () => {
      if (pill.getAttribute('data-locked') === 'true') return;
      const key = pill.getAttribute('data-source');
      const metaItem = SOURCE_CATALOG.find((x) => x.key === key);
      if (!key || !metaItem) return;

      sourceState[key] = !sourceState[key];
      const on = sourceState[key];
      pill.classList.toggle('selected', on);
      pill.setAttribute('aria-pressed', String(on));
      const metaEl = pill.querySelector('.source-pill-meta');
      if (metaEl) metaEl.textContent = on ? metaItem.onMeta : metaItem.offMeta;
      renderBentoSources();
    });
  });
  renderBentoSources();

  /* ========================================================================
     6. Sticky-Scroll Interface Showcase (Desktop Scroll + Mobile Tabs)
     ======================================================================== */
  const stickyImgs = [
    document.getElementById('stickyImg0'),
    document.getElementById('stickyImg1'),
    document.getElementById('stickyImg2')
  ];
  const chapters = Array.from(document.querySelectorAll('.sticky-chapter'));
  const stickyDots = Array.from(document.querySelectorAll('.sticky-dot'));
  const mobileTabs = Array.from(document.querySelectorAll('.mobile-gallery-tabs .gallery-tab'));
  let activeChapter = 0;

  const setActiveChapter = (idx) => {
    const safeIdx = Math.max(0, Math.min(chapters.length - 1, idx));
    activeChapter = safeIdx;
    stickyImgs.forEach((img, i) => {
      if (img) img.classList.toggle('active', i === safeIdx);
    });
    chapters.forEach((ch, i) => {
      ch.classList.toggle('active', i === safeIdx);
    });
    stickyDots.forEach((dot, i) => {
      dot.classList.toggle('active', i === safeIdx);
      dot.setAttribute('aria-selected', String(i === safeIdx));
    });
    mobileTabs.forEach((tab, i) => {
      tab.classList.toggle('active', i === safeIdx);
      tab.setAttribute('aria-selected', String(i === safeIdx));
    });
  };

  // Scroll-driven activation on desktop (> 833px)
  if ('IntersectionObserver' in window && chapters.length > 0) {
    const chapterObs = new IntersectionObserver(
      (entries) => {
        if (mobileMedia.matches) return;
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            const idx = Number(entry.target.getAttribute('data-chapter')) || 0;
            setActiveChapter(idx);
          }
        });
      },
      { rootMargin: '-34% 0px -46% 0px', threshold: 0.05 }
    );
    chapters.forEach((ch) => chapterObs.observe(ch));
  }

  // Click a chapter or dot to focus cleanly
  chapters.forEach((ch, idx) => {
    ch.addEventListener('click', () => {
      setActiveChapter(idx);
      if (!mobileMedia.matches) {
        ch.scrollIntoView({ behavior: prefersReducedMotion ? 'auto' : 'smooth', block: 'center' });
      }
    });
  });

  stickyDots.forEach((dot, idx) => {
    dot.addEventListener('click', () => {
      setActiveChapter(idx);
      if (!mobileMedia.matches && chapters[idx]) {
        chapters[idx].scrollIntoView({ behavior: prefersReducedMotion ? 'auto' : 'smooth', block: 'center' });
      }
    });
  });

  mobileTabs.forEach((tab, idx) => {
    tab.addEventListener('click', () => setActiveChapter(idx));
  });

  setActiveChapter(activeChapter);

  /* ========================================================================
     7. Widescreen & Desktop Showcase Switcher (macOS / iPad)
     ======================================================================== */
  const wideTabs = Array.from(document.querySelectorAll('#widescreenShowcase .widescreen-tab'));
  const wideImgs = Array.from(document.querySelectorAll('#widescreenShowcase .wide-slide-img'));
  const wideStage = document.getElementById('widescreenStage');
  const wideCaption = document.getElementById('widescreenCaption');

  const WIDE_META = [
    {
      device: 'macbook',
      caption: 'macOS 沉浸逐字舞台 · 桌面专属五档字号可调，触控板双指自然滚词'
    },
    {
      device: 'macbook',
      caption: 'macOS 深色桌面 · 液态玻璃侧边栏、悬浮播控胶囊与 Finder 整文件夹拖入'
    },
    {
      device: 'ipad',
      caption: '宽屏双栏播放页 · iPad 与折叠屏展开态自动适配'
    }
  ];

  const setActiveWide = (idx) => {
    const safeIdx = Math.max(0, Math.min(WIDE_META.length - 1, idx));
    const meta = WIDE_META[safeIdx];
    wideTabs.forEach((tab, i) => {
      const on = i === safeIdx;
      tab.classList.toggle('active', on);
      tab.setAttribute('aria-selected', String(on));
    });
    wideImgs.forEach((img, i) => {
      img.classList.toggle('active', i === safeIdx);
    });
    if (wideStage) wideStage.setAttribute('data-device', meta.device);
    if (wideCaption) wideCaption.textContent = meta.caption;
  };

  wideTabs.forEach((tab, idx) => {
    tab.addEventListener('click', () => setActiveWide(idx));
  });
})();
