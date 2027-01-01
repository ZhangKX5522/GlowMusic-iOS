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
     3. Interactive 120Hz Lyrics Stage Preview (Pure Canvas 2D Physics)
     ======================================================================== */
  const canvas = document.getElementById('lumiaLiveCanvas');
  const scrubber = document.getElementById('stageScrubber');
  const curTimeEl = document.getElementById('stageCurTime');
  const remTimeEl = document.getElementById('stageRemTime');
  const playBtn = document.getElementById('stagePlayBtn');
  const transToggleBtn = document.getElementById('stageTransToggle');
  const trackBtns = Array.from(document.querySelectorAll('#stageTrackSwitcher .stage-ctrl-btn'));

  const DEMO_TRACKS = [
    {
      name: '星海微光',
      artist: 'Aurora Ensemble',
      duration: 27.0,
      palette: ['#13203A', '#1F3A5C', '#2E2352', '#101829'],
      glowTint: 'rgba(130, 215, 255, 0.85)',
      lines: [
        {
          start: 1.0,
          end: 5.5,
          right: false,
          trans: 'Soft starlight drifts closer',
          spans: [{ text: '微光慢慢靠近', s: 1.0, e: 5.5, long: true }]
        },
        {
          start: 6.0,
          end: 9.2,
          right: true,
          trans: 'Echoes rising from afar tonight',
          spans: [
            { text: '听见远处回响 ', s: 6.0, e: 6.9, long: false },
            { text: 'Tonight', s: 6.9, e: 9.2, long: true }
          ]
        },
        {
          start: 10.0,
          end: 14.8,
          right: false,
          trans: 'A sea of stars breathing softly',
          spans: [
            { text: '星', s: 10.0, e: 10.7, long: false },
            { text: '海', s: 10.7, e: 11.6, long: false },
            { text: '在', s: 11.6, e: 13.0, long: true },
            { text: '呼吸', s: 13.0, e: 14.8, long: true }
          ]
        },
        {
          start: 15.4,
          end: 20.2,
          right: true,
          trans: 'Beneath the silver glow',
          spans: [
            { text: 'Under ', s: 15.4, e: 16.6, long: false },
            { text: 'the ', s: 16.6, e: 17.5, long: false },
            { text: 'silver', s: 17.5, e: 20.2, long: true }
          ]
        },
        {
          start: 21.0,
          end: 26.2,
          right: false,
          trans: 'Through the quiet resonance of night',
          spans: [
            { text: '这', s: 21.0, e: 21.8, long: false },
            { text: '夜', s: 21.8, e: 22.8, long: false },
            { text: '色', s: 22.8, e: 24.3, long: true },
            { text: '长鸣', s: 24.3, e: 26.2, long: true }
          ]
        }
      ]
    },
    {
      name: '落日长廊',
      artist: 'Lumen Quartet',
      duration: 27.0,
      palette: ['#2D1626', '#4A1D35', '#52222E', '#181020'],
      glowTint: 'rgba(255, 160, 150, 0.85)',
      lines: [
        {
          start: 1.0,
          end: 5.4,
          right: false,
          trans: 'Warm amber fades across the glass',
          spans: [
            { text: '余晖', s: 1.0, e: 2.6, long: true },
            { text: '落进长廊', s: 2.6, e: 5.4, long: true }
          ]
        },
        {
          start: 6.0,
          end: 10.4,
          right: true,
          trans: 'Hold this moment in silence',
          spans: [
            { text: 'Hold ', s: 6.0, e: 7.0, long: false },
            { text: 'the ', s: 7.0, e: 7.6, long: false },
            { text: 'stillness', s: 7.6, e: 10.4, long: true }
          ]
        },
        {
          start: 11.0,
          end: 15.8,
          right: false,
          trans: 'Every note settles without haste',
          spans: [
            { text: '弦音', s: 11.0, e: 12.6, long: true },
            { text: '随晚风', s: 12.6, e: 14.0, long: false },
            { text: '停驻', s: 14.0, e: 15.8, long: true }
          ]
        },
        {
          start: 16.4,
          end: 21.2,
          right: false,
          trans: 'No noise between the melodies',
          spans: [
            { text: '在无声处', s: 16.4, e: 18.4, long: false },
            { text: '听见回响', s: 18.4, e: 21.2, long: true }
          ]
        },
        {
          start: 21.8,
          end: 26.2,
          right: true,
          trans: 'Until dusk becomes night',
          spans: [{ text: '暮色缓缓沉落', s: 21.8, e: 26.2, long: true }]
        }
      ]
    },
    {
      name: '静夜前奏',
      artist: 'Koto & Strings',
      duration: 27.0,
      palette: ['#0E2623', '#163D38', '#142A36', '#0A1518'],
      glowTint: 'rgba(130, 235, 200, 0.85)',
      lines: [
        {
          start: 1.0,
          end: 5.5,
          right: false,
          trans: 'Rain taps softly along cedar eaves',
          spans: [{ text: '细雨轻叩林间檐', s: 1.0, e: 5.5, long: true }]
        },
        {
          start: 6.2,
          end: 10.6,
          right: false,
          trans: 'Clear tones drift across the courtyard',
          spans: [
            { text: '清音', s: 6.2, e: 7.8, long: true },
            { text: '穿过', s: 7.8, e: 8.9, long: false },
            { text: '静夜', s: 8.9, e: 10.6, long: true }
          ]
        },
        {
          start: 11.2,
          end: 16.0,
          right: true,
          trans: 'Breathe in the cool cedar air',
          spans: [
            { text: 'Quiet ', s: 11.2, e: 12.6, long: false },
            { text: 'forest ', s: 12.6, e: 14.0, long: false },
            { text: 'echo', s: 14.0, e: 16.0, long: true }
          ]
        },
        {
          start: 16.8,
          end: 21.6,
          right: false,
          trans: 'Every syllable glows in its own time',
          spans: [{ text: '每一拍皆有微光', s: 16.8, e: 21.6, long: true }]
        },
        {
          start: 22.2,
          end: 26.4,
          right: false,
          trans: 'Rest here for a while',
          spans: [{ text: '此刻只剩音乐', s: 22.2, e: 26.4, long: true }]
        }
      ]
    }
  ];

  const formatMMSS = (sec) => {
    const s = Math.max(0, Math.floor(sec));
    const m = Math.floor(s / 60);
    const r = s % 60;
    return `${m}:${r < 10 ? '0' : ''}${r}`;
  };

  if (canvas) {
    const ctx = canvas.getContext('2d');
    let trackIndex = 0;
    let isPlaying = !prefersReducedMotion;
    let showTranslation = true;
    let playhead = 11.6;
    let scrollY = 0;
    let lastTs = 0;
    let lineHits = [];

    const resizeCanvas = () => {
      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.max(1, Math.round(rect.width * dpr));
      canvas.height = Math.max(1, Math.round(rect.height * dpr));
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    };
    resizeCanvas();
    window.addEventListener('resize', resizeCanvas);

    if (playBtn) {
      playBtn.textContent = isPlaying ? '暂停预览' : '继续预览';
      playBtn.addEventListener('click', () => {
        isPlaying = !isPlaying;
        playBtn.textContent = isPlaying ? '暂停预览' : '继续预览';
      });
    }

    if (transToggleBtn) {
      transToggleBtn.addEventListener('click', () => {
        showTranslation = !showTranslation;
        transToggleBtn.classList.toggle('active', showTranslation);
        transToggleBtn.setAttribute('aria-pressed', String(showTranslation));
      });
    }

    trackBtns.forEach((btn) => {
      btn.addEventListener('click', () => {
        const idx = Number(btn.getAttribute('data-track')) || 0;
        trackIndex = idx;
        playhead = 11.2;
        trackBtns.forEach((b) => {
          const active = b === btn;
          b.classList.toggle('active', active);
          b.setAttribute('aria-selected', String(active));
        });
      });
    });

    if (scrubber) {
      scrubber.addEventListener('input', () => {
        playhead = parseFloat(scrubber.value) || 0;
      });
    }

    canvas.addEventListener('click', (ev) => {
      const rect = canvas.getBoundingClientRect();
      const y = ev.clientY - rect.top;
      for (let i = 0; i < lineHits.length; i++) {
        if (y >= lineHits[i].top && y <= lineHits[i].bottom) {
          playhead = lineHits[i].start + 0.12;
          if (!isPlaying) {
            isPlaying = true;
            if (playBtn) playBtn.textContent = '暂停预览';
          }
          break;
        }
      }
    });

    const renderFrame = (ts) => {
      const dt = lastTs > 0 ? Math.min(0.05, Math.max(0.001, (ts - lastTs) / 1000)) : 1 / 60;
      lastTs = ts;

      const tr = DEMO_TRACKS[trackIndex];
      if (isPlaying) {
        playhead += dt;
        if (playhead >= tr.duration) {
          playhead = 0.8;
        }
      }

      if (scrubber) scrubber.value = playhead.toFixed(2);
      if (curTimeEl) curTimeEl.textContent = formatMMSS(playhead);
      if (remTimeEl) remTimeEl.textContent = `-${formatMMSS(Math.max(0, tr.duration - playhead))}`;

      const rect = canvas.getBoundingClientRect();
      const w = rect.width;
      const h = rect.height;
      const t = ts * 0.001;

      // 4-Layer Rotating Dark-Velvet Fluid Backdrop (inherent to Lumia Stage preview)
      ctx.fillStyle = tr.palette[3];
      ctx.fillRect(0, 0, w, h);

      const drawCloud = (cx, cy, radius, color, alpha) => {
        const g = ctx.createRadialGradient(cx, cy, 0, cx, cy, radius);
        g.addColorStop(0, color);
        g.addColorStop(1, 'rgba(0,0,0,0)');
        ctx.save();
        ctx.globalAlpha = alpha;
        ctx.fillStyle = g;
        ctx.fillRect(0, 0, w, h);
        ctx.restore();
      };

      drawCloud(w * (0.28 + 0.14 * Math.sin(t * 0.28)), h * (0.26 + 0.12 * Math.cos(t * 0.22)), w * 0.72, tr.palette[1], 0.88);
      drawCloud(w * (0.74 + 0.15 * Math.cos(t * 0.24)), h * (0.68 + 0.14 * Math.sin(t * 0.31)), w * 0.68, tr.palette[2], 0.78);
      drawCloud(w * (0.48 + 0.18 * Math.sin(t * 0.19 + 1.4)), h * (0.48 + 0.15 * Math.cos(t * 0.25)), w * 0.56, tr.palette[0], 0.65);

      // Subtle velvet scrim for crisp typography contrast
      ctx.fillStyle = 'rgba(8, 10, 16, 0.26)';
      ctx.fillRect(0, 0, w, h);

      // Determine active line index
      let activeIdx = 0;
      for (let i = 0; i < tr.lines.length; i++) {
        if (playhead + 0.25 >= tr.lines[i].start) {
          activeIdx = i;
        }
      }

      const rowStride = showTranslation ? 92 : 68;
      const anchorY = h * 0.34;
      const targetScroll = activeIdx * rowStride;
      scrollY += (targetScroll - scrollY) * Math.min(1, dt * 7.5);

      const padX = Math.max(24, w * 0.075);
      const fontSize = w < 420 ? 25 : 31;
      lineHits = [];

      tr.lines.forEach((line, idx) => {
        const y = anchorY + idx * rowStride - scrollY;
        if (y < -80 || y > h + 80) return;

        const dist = Math.abs(idx - activeIdx);
        const isActive = idx === activeIdx;
        const baseAlpha = isActive ? 0.38 : Math.max(0.16, 0.42 - dist * 0.11);
        const litAlpha = isActive ? 0.99 : Math.max(0.24, 0.5 - dist * 0.1);

        lineHits.push({ top: y - 10, bottom: y + rowStride - 16, start: line.start });

        ctx.save();
        ctx.font = `600 ${fontSize}px "SF Pro Display", -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif`;
        ctx.textBaseline = 'top';

        // Measure total line width for right-aligned duet vocals
        let totalW = 0;
        const widths = line.spans.map((sp) => {
          const mw = ctx.measureText(sp.text).width;
          totalW += mw;
          return mw;
        });

        let cursorX = line.right ? Math.max(padX, w - padX - totalW) : padX;

        // Subtle DoF softness on distant non-active lines
        const blurPx = isActive ? 0 : Math.min(4.5, dist * 1.8);
        if (blurPx > 0.2 && 'filter' in ctx) {
          ctx.filter = `blur(${blurPx.toFixed(1)}px)`;
        }

        line.spans.forEach((sp, sIdx) => {
          const sw = widths[sIdx];
          const progress = Math.max(0, Math.min(1, (playhead - sp.s) / Math.max(0.05, sp.e - sp.s)));
          const isSweeping = isActive && playhead >= sp.s && playhead <= sp.e + 0.35;
          const isLongActive = sp.long && isSweeping;

          const lift = isActive && playhead >= sp.s ? (isLongActive ? 2.8 * Math.sin(Math.min(1, progress) * Math.PI) + 1.2 : 1.0) : 0;
          const scale = isLongActive ? 1.0 + 0.055 * Math.sin(Math.min(1, progress) * Math.PI) : 1.0;

          ctx.save();
          if (scale > 1.001) {
            const cx = cursorX + sw * 0.5;
            const cy = y - lift + fontSize * 0.5;
            ctx.translate(cx, cy);
            ctx.scale(scale, scale);
            ctx.translate(-cx, -cy);
          }

          // Apple 5pt crisp contour outer glow on active long notes
          if (isLongActive) {
            ctx.shadowBlur = 11;
            ctx.shadowColor = tr.glowTint;
          } else if (isActive && progress > 0) {
            ctx.shadowBlur = 5;
            ctx.shadowColor = 'rgba(255, 255, 255, 0.36)';
          } else {
            ctx.shadowBlur = 0;
            ctx.shadowColor = 'rgba(0,0,0,0)';
          }

          if (isActive) {
            const feather = 28;
            const frontX = cursorX + sw * progress + (progress > 0 ? feather * 0.45 : 0);
            const leftX = frontX - feather;
            if (progress <= 0) {
              ctx.fillStyle = `rgba(255, 255, 255, ${baseAlpha})`;
            } else if (leftX >= cursorX + sw) {
              ctx.fillStyle = `rgba(255, 255, 255, ${litAlpha})`;
            } else {
              const grad = ctx.createLinearGradient(leftX, y, frontX, y);
              grad.addColorStop(0, `rgba(255, 255, 255, ${litAlpha})`);
              grad.addColorStop(1, `rgba(255, 255, 255, ${baseAlpha})`);
              ctx.fillStyle = grad;
            }
          } else {
            ctx.fillStyle = `rgba(255, 255, 255, ${baseAlpha})`;
          }

          ctx.fillText(sp.text, cursorX, y - lift);
          ctx.restore();

          cursorX += sw;
        });

        // Translation subtitle
        if (showTranslation && line.trans) {
          ctx.shadowBlur = 0;
          ctx.shadowColor = 'rgba(0,0,0,0)';
          ctx.font = `400 15px "SF Pro Text", -apple-system, BlinkMacSystemFont, sans-serif`;
          ctx.fillStyle = `rgba(255, 255, 255, ${isActive ? 0.72 : Math.max(0.14, 0.34 - dist * 0.08)})`;
          ctx.textAlign = line.right ? 'right' : 'left';
          ctx.fillText(line.trans, line.right ? w - padX : padX, y + fontSize + 10);
          ctx.textAlign = 'left';
        }

        ctx.restore();
      });

      // Top & bottom quiet edge fade masks
      const topMask = ctx.createLinearGradient(0, 0, 0, 54);
      topMask.addColorStop(0, 'rgba(11, 13, 20, 0.92)');
      topMask.addColorStop(1, 'rgba(11, 13, 20, 0)');
      ctx.fillStyle = topMask;
      ctx.fillRect(0, 0, w, 54);

      const botMask = ctx.createLinearGradient(0, h - 62, 0, h);
      botMask.addColorStop(0, 'rgba(11, 13, 20, 0)');
      botMask.addColorStop(1, 'rgba(11, 13, 20, 0.94)');
      ctx.fillStyle = botMask;
      ctx.fillRect(0, h - 62, w, 62);

      requestAnimationFrame(renderFrame);
    };

    requestAnimationFrame(renderFrame);
  }

  // Flip between real iPhone lyrics shot and cover shot
  const flipToLyricsBtn = document.getElementById('flipToLyricsBtn');
  const flipToCoverBtn = document.getElementById('flipToCoverBtn');
  const realShotLyrics = document.getElementById('realShotLyrics');
  const realShotCover = document.getElementById('realShotCover');

  if (flipToLyricsBtn && flipToCoverBtn && realShotLyrics && realShotCover) {
    const setFlip = (showLyrics) => {
      realShotLyrics.style.opacity = showLyrics ? '1' : '0';
      realShotCover.style.opacity = showLyrics ? '0' : '1';
      flipToLyricsBtn.classList.toggle('active', showLyrics);
      flipToCoverBtn.classList.toggle('active', !showLyrics);
      flipToLyricsBtn.setAttribute('aria-selected', String(showLyrics));
      flipToCoverBtn.setAttribute('aria-selected', String(!showLyrics));
    };
    flipToLyricsBtn.addEventListener('click', () => setFlip(true));
    flipToCoverBtn.addEventListener('click', () => setFlip(false));
  }

  /* ========================================================================
     4. Interactive Multi-Source Zero-Leak Configurator
     ======================================================================== */
  const sourceChips = Array.from(document.querySelectorAll('#sourceConfigurator .config-chip'));
  const activeCountEl = document.getElementById('activeSourceCount');
  const blockedCountEl = document.getElementById('blockedSourceCount');
  const endpointsEl = document.getElementById('telemetryEndpoints');

  const SOURCE_META = [
    { key: 'netease', host: 'music.163.com', label: '网易云音乐与播客（主源）' },
    { key: 'bilibili', host: 'api.bilibili.com', label: '哔哩哔哩 DASH 音轨' },
    { key: 'qq', host: 'u.y.qq.com', label: 'QQ 音乐与 QRC 词源' },
    { key: 'kugou', host: 'gateway.kugou.com', label: '酷狗概念版与 KRC 词源' },
    { key: 'apple', host: 'itunes.apple.com', label: 'Apple Music 搜索目录' }
  ];

  const sourceState = {
    netease: true,
    local: true,
    bilibili: true,
    qq: false,
    kugou: false,
    apple: false
  };

  const renderSourceTelemetry = () => {
    let activeOnline = 0;
    let blockedOnline = 0;
    const rows = SOURCE_META.map((item) => {
      const enabled = Boolean(sourceState[item.key]);
      if (enabled) activeOnline += 1;
      else blockedOnline += 1;
      return (
        `<div class="endpoint-line">` +
        `<span><strong>${item.label}</strong> <span class="endpoint-host">${item.host}</span></span>` +
        `<span class="${enabled ? 'endpoint-status-on' : 'endpoint-status-off'}">${enabled ? '按需直连' : '0 字节 · 已阻断'}</span>` +
        `</div>`
      );
    });
    if (activeCountEl) activeCountEl.textContent = String(activeOnline);
    if (blockedCountEl) blockedCountEl.textContent = String(blockedOnline);
    if (endpointsEl) endpointsEl.innerHTML = rows.join('');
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
      if (badge) badge.textContent = on ? '已开启' : '静默关闭';
      renderSourceTelemetry();
    });
  });
  renderSourceTelemetry();

  /* ========================================================================
     5. UI Craftsmanship Interactive Gallery
     ======================================================================== */
  const GALLERY_SLIDES = [
    {
      eyebrow: '01 / 03 · 本地优先首屏',
      title: '四行极简入口，直达你的曲库。',
      lead: '将「本地音乐、下载管理、最近播放、平台曲库」收束为统一的四行结构，下方以双列高清圆角封面直接呈献你的收藏。',
      points: [
        '统一品牌红色图标秩序，彻底告别杂乱的多色图标堆砌。',
        '原生 iOS 26 液态玻璃悬浮底栏与迷你播控条，滚动时折射下方封面色彩。',
        '右上角仅保留单一设置入口，零冗余按钮占据视野。'
      ]
    },
    {
      eyebrow: '02 / 03 · 多播放列表断点',
      title: '每个播放列表，都有独立的记忆。',
      lead: '为长音频播客、深夜器乐与日常通勤分别建立列表。无论切换多少次，回来时仍稳稳保留上次暂停的曲目与分秒。',
      points: [
        '独立记录曲目、精确分秒与播放/暂停态，切换列表绝不清空旧进度。',
        '移除一切冗余角标与拥挤提示，歌单标题、状态与封面比例从容呼吸。',
        '左滑快速删除与批量管理，单手操作流畅利落。'
      ]
    },
    {
      eyebrow: '03 / 03 · 沉浸封面与动态取色',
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
  const gEyebrow = document.getElementById('galleryEyebrow');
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
    if (gEyebrow) gEyebrow.textContent = data.eyebrow;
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
