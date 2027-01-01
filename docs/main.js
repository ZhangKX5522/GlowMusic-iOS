(() => {
  'use strict';

  const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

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
     2. Scroll Reveal & Subtle Hardware Parallax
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
      { threshold: 0.14, rootMargin: '0px 0px -36px 0px' }
    );
    revealNodes.forEach((el) => observer.observe(el));
  } else {
    revealNodes.forEach((el) => el.classList.add('in-view'));
  }

  // Sub-nav active section highlight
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

  // Subtle hero triptych scroll parallax (GPU transform only)
  const parallaxNodes = Array.from(document.querySelectorAll('[data-parallax]'));
  if (!prefersReducedMotion && parallaxNodes.length > 0) {
    let ticking = false;
    const applyParallax = () => {
      ticking = false;
      const scrollY = window.scrollY || 0;
      const ratio = Math.max(0, Math.min(1, scrollY / 680));
      parallaxNodes.forEach((node) => {
        const amp = Number(node.getAttribute('data-parallax')) || 0;
        node.style.transform = `translate3d(0, ${(ratio * amp).toFixed(1)}px, 0)`;
      });
    };
    window.addEventListener(
      'scroll',
      () => {
        if (!ticking) {
          ticking = true;
          requestAnimationFrame(applyParallax);
        }
      },
      { passive: true }
    );
  }

  /* ========================================================================
     3. Interactive Unified Multi-Source Selector
     ======================================================================== */
  const sourceChips = Array.from(document.querySelectorAll('#sourceConfigurator .config-chip'));
  const activeCountEl = document.getElementById('activeSourceCount');
  const blockedCountEl = document.getElementById('blockedSourceCount');
  const summaryEl = document.getElementById('activeSourceSummary');

  const SOURCE_ORDER = [
    { key: 'netease', label: '网易云音乐与播客' },
    { key: 'bilibili', label: '哔哩哔哩' },
    { key: 'qq', label: 'QQ 音乐' },
    { key: 'kugou', label: '酷狗概念版' },
    { key: 'apple', label: 'Apple Music' },
    { key: 'local', label: '本地无损' }
  ];

  const sourceState = {
    netease: true,
    bilibili: true,
    qq: false,
    kugou: false,
    apple: false,
    local: true
  };

  const renderSourceSummary = () => {
    const activeLabels = [];
    let dormantCount = 0;

    SOURCE_ORDER.forEach((item) => {
      if (sourceState[item.key]) {
        activeLabels.push(item.label);
      } else {
        dormantCount += 1;
      }
    });

    if (activeCountEl) activeCountEl.textContent = String(activeLabels.length);
    if (blockedCountEl) blockedCountEl.textContent = String(dormantCount);
    if (summaryEl) {
      summaryEl.textContent = `已汇聚：${activeLabels.join(' · ')}`;
    }
  };

  sourceChips.forEach((chip) => {
    chip.addEventListener('click', () => {
      if (chip.getAttribute('data-locked') === 'true') return;
      const key = chip.getAttribute('data-source');
      if (!key) return;
      sourceState[key] = !sourceState[key];
      const on = sourceState[key];
      chip.classList.toggle('selected', on);
      chip.setAttribute('aria-pressed', String(on));
      const badge = chip.querySelector('.config-chip-state');
      if (badge) badge.textContent = on ? '已开启' : '按需开启';
      renderSourceSummary();
    });
  });
  renderSourceSummary();

  /* ========================================================================
     4. UI Craftsmanship Interactive Gallery
     ======================================================================== */
  const GALLERY_SLIDES = [
    {
      title: '四行极简入口，直达你的曲库。',
      lead: '将「本地音乐、下载管理、最近播放、平台曲库」收束为统一的四行结构，下方以双列高清圆角封面直接呈献你的收藏。',
      points: [
        '统一品牌红色图标秩序，彻底告别杂乱的多色图标堆砌。',
        '原生 iOS 26 液态玻璃悬浮底栏与迷你播控条，滚动时折射下方封面色彩。',
        '右上角仅保留单一设置入口，零冗余按钮占据视野。'
      ]
    },
    {
      title: '每个播放列表，都有独立的记忆。',
      lead: '为长音频播客、深夜器乐与日常通勤分别建立列表。无论切换多少次，回来时仍稳稳保留上次暂停的曲目与分秒。',
      points: [
        '独立记录曲目、精确分秒与播放/暂停态，切换列表绝不清空旧进度。',
        '移除一切冗余角标与拥挤提示，歌单标题、状态与封面比例从容呼吸。',
        '左滑快速删除与批量管理，单手操作流畅利落。'
      ]
    },
    {
      title: '暗丝绒流光，由专辑封面自然生长。',
      lead: '离线封面一经加载即提取 6 色暗丝绒调色板，驱动底层四层旋转流体与呼吸阴影，无需任何生硬贴图。',
      points: [
        '封面与逐字歌词双形态丝滑过渡，点击封面与歌词按钮即时切换。',
        '双弹簧曲线与 120Hz 实时跟手进度条，拖动间逐字预览同步响应。',
        '折叠屏与 iPad 宽屏自动展开双栏布局：左封面播控，右常驻逐字舞台。'
      ]
    }
  ];

  let activeSlide = 0;
  const galleryTabs = Array.from(document.querySelectorAll('.gallery-tab'));
  const galleryImgs = [
    document.getElementById('galleryImg0'),
    document.getElementById('galleryImg1'),
    document.getElementById('galleryImg2')
  ];
  const gTitle = document.getElementById('galleryTitle');
  const gLead = document.getElementById('galleryLead');
  const gPoints = document.getElementById('galleryPoints');
  const gCounter = document.getElementById('galleryCounter');
  const prevBtn = document.getElementById('galleryPrevBtn');
  const nextBtn = document.getElementById('galleryNextBtn');

  const setGallerySlide = (idx) => {
    activeSlide = (idx + GALLERY_SLIDES.length) % GALLERY_SLIDES.length;
    const data = GALLERY_SLIDES[activeSlide];
    galleryTabs.forEach((tab, i) => {
      const on = i === activeSlide;
      tab.classList.toggle('active', on);
      tab.setAttribute('aria-selected', String(on));
    });
    galleryImgs.forEach((img, i) => {
      if (img) img.style.opacity = i === activeSlide ? '1' : '0';
    });
    if (gTitle) gTitle.textContent = data.title;
    if (gLead) gLead.textContent = data.lead;
    if (gPoints) {
      gPoints.innerHTML = data.points.map((pt) => `<li>${pt}</li>`).join('');
    }
    if (gCounter) gCounter.textContent = `${activeSlide + 1} / ${GALLERY_SLIDES.length}`;
  };

  galleryTabs.forEach((tab) => {
    tab.addEventListener('click', () => {
      setGallerySlide(Number(tab.getAttribute('data-slide')) || 0);
    });
  });
  if (prevBtn) prevBtn.addEventListener('click', () => setGallerySlide(activeSlide - 1));
  if (nextBtn) nextBtn.addEventListener('click', () => setGallerySlide(activeSlide + 1));
})();
