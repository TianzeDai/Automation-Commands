/*
 * 中国大学MOOC（icourse163）自动播放 / 文档浏览控制器
 * 由 macOS 自动化指令 app 每 2 秒注入执行一次。
 *
 * 只处理“视频”和“文档”，不点测验答案、不提交作业、不代发讨论。
 * 返回状态码给 AppleScript：playing / paging / next / advancing / done / waiting ...
 */
(() => {
  'use strict';

  const C = window.__AL_CONFIG || { video: true, doc: true, speed: 1.5 };
  const BADGE_ID = 'al-auto-badge';
  const S = (window.__AL_MOOC_STATE ||= {
    url: location.href,
    endedAt: 0,
    docEndAt: 0,
    nextClickedAt: 0,
    autoNextClicked: false,
    playAttemptAt: 0,
    startAt: 0,
    lastDocPage: '',
    speedMenuAt: 0,
    speedAttemptAt: 0
  });

  if (S.url !== location.href) {
    S.url = location.href;
    S.endedAt = 0;
    S.docEndAt = 0;
    S.nextClickedAt = 0;
    S.autoNextClicked = false;
    S.playAttemptAt = 0;
    S.startAt = 0;
    S.lastDocPage = '';
    S.speedMenuAt = 0;
    S.speedAttemptAt = 0;
  }

  const now = Date.now();
  const path = location.pathname || '';

  // A direct/headless visit can land on the course introduction page.
  // Enter the learning space before the normal content controller runs.
  // Old-style learning URL is still accepted by the site and bypasses the
  // announcement redirect that the new /mooc/learn route applies.
  if (C.courseURL && (/\/course\//.test(path) || /\/mooc\/learn\//.test(path))) {
    try {
      const u = new URL(C.courseURL);
      const m = u.pathname.match(/(?:mooc\/)?learn\/([^/]+)/);
      if (m) {
        const tid = u.searchParams.get('tid') || '';
        const next = 'https://www.icourse163.org/learn/' + m[1] + (tid ? '?tid=' + tid : '') + '#/learn/content';
        if (location.href.indexOf('/learn/' + m[1]) < 0) { location.href = next; return 'enter-old-learn'; }
      }
    } catch (_) {}
  }

  // Direct visits often land on the course announcement tab. Move to the
  // courseware/content tab before the normal controller runs.
  if (/\/mooc\/learn\//.test(path) && !/\/content/.test(path) && !document.querySelector('video')) {
    const tab = [...document.querySelectorAll('a,div,span,li')].find((el) => {
      const t = (el.innerText || '').trim();
      return (t === '课件' || t === '学习内容') && el.offsetWidth > 0;
    });
    if (tab) {
      tab.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window }));
      return 'content-tab';
    }
    const next = location.href.replace(/\/(announce|announcement|info)(\?|$)/, '/content$2');
    if (next !== location.href) { location.href = next; return 'content-url'; }
  }

  if (/\/course\//.test(path) && !document.querySelector('video')) {
    try {
      const original = new URL(C.courseURL || '');
      const m = original.pathname.match(/(?:mooc\/)?learn\/([^/]+)/);
      if (m) {
        const tid = original.searchParams.get('tid') || '';
        const next = 'https://www.icourse163.org/learn/' + m[1] + (tid ? '?tid=' + tid : '');
        if (location.href.indexOf(next) !== 0) { location.href = next; return 'enter-course-url'; }
      }
    } catch (_) {}
    const enter = [...document.querySelectorAll('a,button,div,span')].find((el) => {
      const t = (el.innerText || '').trim();
      return /进入学习|继续学习|已参加/.test(t) && t.length < 40 && el.offsetWidth > 0;
    });
    if (enter) {
      const link = enter.closest('a') || enter.querySelector('a');
      if (link && link.href) { location.href = link.href; return 'enter-course'; }
      enter.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window }));
      return 'enter-course';
    }
  }

  const loginURL = /passport|\/login|\/signin|oauth/i.test(location.href);
  const loginBody = /扫码登录|账号登录|密码登录|学号登录/.test(document.body ? document.body.innerText : '');
  if (loginURL || loginBody) {
    setBadge('自动化指令 · 等待登录…', 'warn');
    return 'login-required';
  }

  if (C.paused) {
    const pv = [...document.querySelectorAll('video')].find((x) => x.offsetWidth > 80);
    if (pv) { try { pv.pause(); } catch (_) {} }
    setBadge('自动化指令 · 已暂停', 'warn');
    return 'paused';
  }
  const isList = /\/mooc\/learn\/[^/]+\/content\/?$/.test(path);
  const isContent = /\/mooc\/learn\/[^/]+\/content\/\d+/.test(path);

  const rememberCourseProgress = () => {
    const m = (document.body.innerText || '').match(/学习进度[^0-9]*([0-9]+)[^0-9]*([0-9]+)/);
    if (!m) return;
    const done = Number(m[1]);
    const total = Number(m[2]);
    if (!total) return;
    try {
      sessionStorage.setItem('al_mooc_course', JSON.stringify({
        done, total, percent: Math.round(done * 1000 / total) / 10, explicit: true
      }));
    } catch (_) {}
  };
  rememberCourseProgress();

  const fmt = (seconds) => {
    if (!Number.isFinite(seconds) || seconds < 0) return '--:--';
    const total = Math.floor(seconds);
    const s = total % 60;
    const m = Math.floor(total / 60) % 60;
    const h = Math.floor(total / 3600);
    return h > 0
      ? `${h}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`
      : `${m}:${String(s).padStart(2, '0')}`;
  };

  const isVisible = (el) => {
    if (!el) return false;
    const st = getComputedStyle(el);
    if (st.display === 'none' || st.visibility === 'hidden' || st.opacity === '0') return false;
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0;
  };

  const setBadge = (text, tone = 'ok') => {
    let b = document.getElementById(BADGE_ID);
    if (!b) {
      b = document.createElement('div');
      b.id = BADGE_ID;
      b.setAttribute('role', 'status');
      b.style.cssText = [
        'position:fixed', 'right:18px', 'bottom:18px',
        'z-index:2147483647', 'padding:8px 12px', 'border-radius:999px',
        'background:rgba(17,24,39,.92)', 'color:#fff',
        'font:12px/1.45 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif',
        'box-shadow:0 6px 20px rgba(0,0,0,.28)', 'pointer-events:none',
        'max-width:min(560px,calc(100vw - 36px))', 'white-space:nowrap',
        'overflow:hidden', 'text-overflow:ellipsis', 'letter-spacing:0'
      ].join('!important;') + '!important;';
      (document.documentElement || document.body).appendChild(b);
    }
    b.textContent = text;
    b.style.background = tone === 'warn' ? 'rgba(146,64,14,.95)' : 'rgba(17,24,39,.92)';
  };

  const headerButton = (kind) => {
    const buttons = [...document.querySelectorAll('button[aria-label]')];
    if (kind === 'chapter') {
      return buttons.find((b) => {
        const a = b.getAttribute('aria-label') || '';
        return /第.+讲/.test(a) && b.getAttribute('role') !== 'tab' && !/第.+节/.test(a);
      }) || null;
    }
    return buttons.find((b) => {
      const a = b.getAttribute('aria-label') || '';
      return /第.+节/.test(a) && b.getAttribute('role') !== 'tab';
    }) || null;
  };

  const chapterTitle = () => {
    const b = headerButton('chapter');
    return b ? (b.getAttribute('aria-label') || '').trim() : '';
  };

  const sectionTitle = () => {
    const b = headerButton('section');
    return b ? (b.getAttribute('aria-label') || '').trim() : '';
  };

  const popoverButtons = () => {
    const all = [...document.querySelectorAll('div.absolute button[title]')].filter(isVisible);
    return all.sort((a, b) => {
      const ra = a.getBoundingClientRect();
      const rb = b.getBoundingClientRect();
      return ra.top - rb.top || ra.left - rb.left;
    });
  };

  const clickHeader = (kind) => {
    const b = headerButton(kind);
    if (!b) return false;
    b.click();
    return true;
  };

  const selectFirstPopover = () => {
    const btns = popoverButtons();
    if (!btns.length) return false;
    btns[0].click();
    return true;
  };

  const currentPopoverButton = (btns, title) => {
    return btns.find((b) => (b.className || '').includes('bg-primary-50'))
      || btns.find((b) => (b.title || '').trim() === title)
      || null;
  };

  const tabs = () => [...document.querySelectorAll('button[role="tab"][aria-label]')]
    .filter((b) => !/(测验|讨论)/.test(b.getAttribute('aria-label') || ''));

  const currentTab = () => {
    const list = tabs();
    return list.find((b) => b.getAttribute('aria-selected') === 'true')
      || list.find((b) => isVisible(b))
      || null;
  };

  const allTabButtons = () => [...document.querySelectorAll('button[role="tab"][aria-label]')];
  const assessmentTab = (b) => /随堂测试|(^|--)(测验|讨论)$/.test(tabLabel(b));
  const selectedTabButton = () => allTabButtons().find((b) => b.getAttribute('aria-selected') === 'true') || null;

  const tabLabel = (b) => (b ? (b.getAttribute('aria-label') || '').trim() : '');

  const isComplete = (b) => tabLabel(b).includes('已完成');

  const courseCompleted = () => {
    const m = (document.body.innerText || '').match(/学习进度\s*([0-9]+)\s*\/\s*([0-9]+)/);
    return !!m && Number(m[1]) > 0 && Number(m[1]) >= Number(m[2]);
  };

  const clickNextIncomplete = (current) => {
    const list = tabs();
    const idx = list.indexOf(current);
    const after = list.slice(idx + 1).find((b) => !isComplete(b));
    if (after) { after.click(); return 'next'; }
    const before = list.find((b) => !isComplete(b));
    if (before) { before.click(); return 'next'; }
    return 'none';
  };

  const advance = () => {
    const phase = sessionStorage.getItem('al_mooc_advance') || '';
    setBadge('自动化指令 · 正在进入下一节…', 'warn');
    const lastNav = Number(sessionStorage.getItem('al_mooc_last_nav') || 0);
    if (!phase && now - lastNav < 4000) {
      setBadge('自动化指令 · 等待本节加载…', 'warn');
      return 'cooldown';
    }

    if (!phase) {
      if (!popoverButtons().length && !clickHeader('section')) return 'waiting-menu';
      sessionStorage.setItem('al_mooc_advance', 'section-next');
      return 'section-menu';
    }

    if (phase === 'section-next') {
      const btns = popoverButtons();
      if (!btns.length) {
        clickHeader('section');
        return 'waiting-menu';
      }
      const cur = currentPopoverButton(btns, sectionTitle());
      const idx = cur ? btns.indexOf(cur) : -1;
      if (idx >= 0 && idx < btns.length - 1) {
        btns[idx + 1].click();
        sessionStorage.setItem('al_mooc_last_nav', String(now));
        sessionStorage.removeItem('al_mooc_advance');
        return 'next-section';
      }
      // 当前章节的最后一节：打开章菜单
      if (!clickHeader('chapter')) return 'waiting-menu';
      sessionStorage.setItem('al_mooc_advance', 'chapter-next');
      return 'chapter-menu';
    }

    if (phase === 'chapter-next') {
      const btns = popoverButtons();
      if (!btns.length) {
        clickHeader('chapter');
        return 'waiting-menu';
      }
      const cur = currentPopoverButton(btns, chapterTitle());
      const idx = cur ? btns.indexOf(cur) : -1;
      if (idx >= 0 && idx < btns.length - 1) {
        btns[idx + 1].click();
        sessionStorage.setItem('al_mooc_last_nav', String(now));
        sessionStorage.setItem('al_mooc_advance', 'chapter-first-section');
        return 'next-chapter';
      }
      sessionStorage.removeItem('al_mooc_advance');
      return 'done';
    }

    if (phase === 'chapter-first-section') {
      if (!clickHeader('section')) return 'waiting-menu';
      sessionStorage.setItem('al_mooc_advance', 'section-first');
      return 'section-menu';
    }

    if (phase === 'section-first') {
      const btns = popoverButtons();
      if (!btns.length) {
        clickHeader('section');
        return 'waiting-menu';
      }
      btns[0].click();
      sessionStorage.setItem('al_mooc_last_nav', String(now));
      sessionStorage.removeItem('al_mooc_advance');
      return 'first-section';
    }

    sessionStorage.removeItem('al_mooc_advance');
    return 'waiting';
  };

  const applyNativeSpeed = (v) => {
    const target = Number(C.speed) || 1.5;
    const targetLabels = new Set([
      String(target),
      target.toFixed(1),
      target.toFixed(2)
    ]);
    const attemptAt = Number(S.speedAttemptAt || 0);
    const menuAt = Number(S.speedMenuAt || 0);
    const menuOpen = menuAt > 0 && now - menuAt < 4000;

    const visible = (el) => {
      if (!el) return false;
      const r = el.getBoundingClientRect();
      const st = getComputedStyle(el);
      return r.width > 0 && r.height > 0 && st.display !== 'none' && st.visibility !== 'hidden';
    };
    const normalize = (text) => (text || '').replace(/\s+/g, '').replace(/×/g, 'x').toLowerCase();
    const desired = new Set([...targetLabels].map(normalize));
    const speedOption = (el) => {
      const t = normalize(el.innerText || '');
      return [...desired].some((d) => t === d || t === d + 'x' || t === d + '倍' || t === d + '倍速');
    };

    // The speed menu is rendered by the player only after its own button is
    // clicked. Select an option on a later tick; never write playbackRate.
    if (menuOpen) {
      const option = [...document.querySelectorAll('li,div,span,button,a')]
        .filter(visible)
        .filter(speedOption)
        .sort((a, b) => a.getBoundingClientRect().width * a.getBoundingClientRect().height - b.getBoundingClientRect().width * b.getBoundingClientRect().height)[0];
      if (option) {
        option.click();
        S.speedMenuAt = 0;
        S.speedAttemptAt = now;
        return true;
      }
    }
    if (Math.abs(Number(v.playbackRate) - target) < 0.03) {
      S.speedMenuAt = 0;
      return true;
    }
    if (attemptAt && now - attemptAt < 1800) return false;

    const speedButton = [...document.querySelectorAll('button,[role="button"],div,span')]
      .filter(visible)
      .filter((el) => {
        const t = normalize(el.innerText || '');
        const aria = normalize(el.getAttribute && el.getAttribute('aria-label') || '');
        const title = normalize(el.getAttribute && el.getAttribute('title') || '');
        return t === '倍速' || aria === '倍速' || aria.includes('倍速') || title === '倍速'
          || /^[0-9.]+x?$/.test(t) && parseFloat(t) > 0;
      })
      .sort((a, b) => a.getBoundingClientRect().width * a.getBoundingClientRect().height - b.getBoundingClientRect().width * b.getBoundingClientRect().height)[0];
    if (!speedButton) return false;
    S.speedAttemptAt = now;
    S.speedMenuAt = now;
    speedButton.click();
    return false;
  };

  const handleInit = () => {
    // 不再从第一讲第一节开始：直接找当前内容里的第一个未完成项。
    const list = tabs();
    if (!list.length) {
      setBadge('自动化指令 · 正在载入课程内容…', 'warn');
      return 'waiting-tabs';
    }
    const first = list.find((b) => !isComplete(b));
    sessionStorage.setItem('al_mooc_init', 'done');
    if (first) {
      first.click();
      sessionStorage.setItem('al_mooc_last_nav', String(now));
      setBadge('自动化指令 · 已定位到未完成内容…', 'warn');
      return 'resume-incomplete';
    }
    if (courseCompleted()) {
      setBadge('自动化指令 · 该课程已经全部完成');
      return 'all-complete';
    }
    setBadge('自动化指令 · 当前内容均已完成，继续查找下一节…', 'warn');
    return 'resume-none';
  };

  const handleVideo = (cur) => {
    const v = [...document.querySelectorAll('video')]
      .filter((x) => {
        const r = x.getBoundingClientRect();
        return r.width > 80 && r.height > 45;
      })
      .sort((a, b) => {
        const ra = a.getBoundingClientRect();
        const rb = b.getBoundingClientRect();
        return rb.width * rb.height - ra.width * ra.height;
      })[0];

    if (!v) {
      setBadge('自动化指令 · 正在载入视频…', 'warn');
      return 'waiting-video';
    }

    // 有些视频页先显示封面和播放按钮，点击后才真正加载视频源。
    if (!Number.isFinite(v.duration) || v.readyState === 0) {
      if (now - S.startAt > 4000) {
        const playBtn = [...document.querySelectorAll('button[aria-label="播放"]')].find(isVisible);
        if (playBtn) playBtn.click();
        S.startAt = now;
      }
      setBadge('自动化指令 · 正在启动视频…', 'warn');
      return 'video-starting';
    }

    const unitId = new URL(location.href).searchParams.get('unitId') || location.pathname;
    const ticket = unitId + '_' + tabLabel(cur);
    const finishedKey = 'al_mooc_finished_' + ticket;
    const endKey = 'al_mooc_end_' + ticket;
    const reloadKey = 'al_mooc_completion_reload_' + ticket;
    if (sessionStorage.getItem(finishedKey)) {
      // Some players loop back to 0 after reaching the end. Never restart an
      // already-ended unit; wait for, then verify, the platform completion mark.
      try { v.pause(); } catch (_) {}
      const finishedTab = currentTab();
      const marked = finishedTab && isComplete(finishedTab);
      if (marked) {
        const r = clickNextIncomplete(finishedTab);
        if (r === 'next') return 'next';
        return advance();
      }
      const endedAt = Number(sessionStorage.getItem(endKey) || 0);
      if (!endedAt) sessionStorage.setItem(endKey, String(now));
      const reloadAt = Number(sessionStorage.getItem(reloadKey) || 0);
      if (!reloadAt && endedAt && now - endedAt >= 6000) {
        sessionStorage.setItem(reloadKey, String(now));
        setBadge('自动化指令 · 未出现完成标记，刷新页面检查…', 'warn');
        location.reload();
        return 'completion-reload';
      }
      if (reloadAt && now - reloadAt >= 2500) {
        const skipKey = 'al_mooc_skip_missing_' + ticket;
        if (!sessionStorage.getItem(skipKey)) {
          sessionStorage.setItem(skipKey, '1');
          setBadge('自动化指令 · 刷新后仍没有完成标记，准备跳过…', 'warn');
          return 'completion-missing';
        }
        const r = clickNextIncomplete(finishedTab || cur);
        if (r === 'next') {
          setBadge('自动化指令 · 已跳过无标记内容，打开下一项…', 'warn');
          return 'next';
        }
        setBadge('自动化指令 · 已跳过无标记内容，进入下一节…', 'warn');
        return advance();
      }
      setBadge('自动化指令 · 等待平台完成标记…', 'warn');
      return 'completion-wait';
    }

    const auto = document.querySelector('input[aria-label="自动播放下一视频"]');
    if (auto && auto.checked && !S.autoNextClicked) {
      auto.click();
      S.autoNextClicked = true;
    }

    const speed = Number(C.speed) || 1.5;
    applyNativeSpeed(v);

    const label = tabLabel(cur);
    const name = label.replace(/（已完成）|\(已完成\)/g, '');
    const d = v.duration;

    if (v.ended || (Number.isFinite(d) && d > 5 && v.currentTime >= d - 1)) {
      sessionStorage.setItem(finishedKey, '1');
      if (!sessionStorage.getItem(endKey)) sessionStorage.setItem(endKey, String(now));
      if (!S.endedAt) {
        S.endedAt = now;
        setBadge('自动化指令 · 视频结束，等待完成标记…', 'warn');
        return 'video-ended';
      }
      if (now - S.endedAt < 4000) {
        setBadge('自动化指令 · 等待平台确认完成…', 'warn');
        return 'video-check';
      }
      const curNow = currentTab();
      if (curNow && isComplete(curNow)) {
        const r = clickNextIncomplete(curNow);
        if (r === 'next') return 'next';
        return advance();
      }
      const r = clickNextIncomplete(curNow || cur);
      if (r === 'next') return 'next';
      return advance();
    }

    if (v.paused) {
      if (now - S.playAttemptAt < 3000) return 'video-paused';
      S.playAttemptAt = now;
      try {
        const p = v.play();
        if (p && p.then) p.then(() => applyNativeSpeed(v)).catch(() => {});
        if (p && p.catch) p.catch(() => {
          try {
            v.muted = true;
            const p2 = v.play();
            if (p2 && p2.then) p2.then(() => setTimeout(() => { v.muted = false; }, 1200)).catch(() => {});
          } catch (_) {}
        });
      } catch (_) {}
      setBadge(`自动化指令 · 正在播放 ${speed}× · ${name}`);
      return 'video-play';
    }

    setBadge(`自动化指令 · ${speed}× · ${name} · ${fmt(v.currentTime)} / ${fmt(d)}`);
    return 'video-playing';
  };

  const handleDoc = (cur) => {
    const label = tabLabel(cur);
    const name = label.replace(/（已完成）|\(已完成\)/g, '');
    const next = [...document.querySelectorAll('button[aria-label="下一页"]')].find(isVisible);
    const status = document.querySelector('.mooc-docs-reader__page-status');
    const page = status ? (status.innerText || '').replace(/\s+/g, ' ').trim() : '';

    if (!next && !status) {
      setBadge('自动化指令 · 正在载入文档…', 'warn');
      return 'waiting-doc';
    }

    if (next && !next.disabled) {
      // 一个 tick 内连翻两页，减少总耗时；React 会在每次点击后更新按钮状态。
      next.click();
      setTimeout(() => {
        const n = [...document.querySelectorAll('button[aria-label="下一页"]')].find(isVisible);
        if (n && !n.disabled) n.click();
      }, 500);
      S.docEndAt = 0;
      setBadge(`自动化指令 · 正在浏览文档 · ${name}${page ? ' · ' + page : ''}`);
      return 'doc-paging';
    }

    if (!S.docEndAt) {
      S.docEndAt = now;
      setBadge('自动化指令 · 文档到最后一页，等待完成标记…', 'warn');
      return 'doc-end';
    }

    if (now - S.docEndAt < 5000) {
      setBadge('自动化指令 · 等待平台确认文档完成…', 'warn');
      return 'doc-check';
    }

    const curNow = currentTab();
    if (curNow && isComplete(curNow)) {
      const r = clickNextIncomplete(curNow);
      if (r === 'next') return 'next';
      return advance();
    }

    // 文档完成状态有时要刷新页面才会显示。只刷新一次，避免死循环。
    const unitId = new URL(location.href).searchParams.get('unitId') || 'unknown';
    const reloadKey = 'al_doc_reload_' + unitId;
    if (!sessionStorage.getItem(reloadKey)) {
      sessionStorage.setItem(reloadKey, '1');
      setBadge('自动化指令 · 刷新页面确认文档完成…', 'warn');
      location.reload();
      return 'doc-reload';
    }

    if (now - S.docEndAt > 25000) {
      setBadge('自动化指令 · 文档已翻完，但平台没有打勾', 'warn');
      return 'doc-not-complete';
    }

    setBadge('自动化指令 · 等待文档完成标记…', 'warn');
    return 'doc-check';
  };

  // 课程目录页：点“继续学习”进入内容页。
  if (isList) {
    if (sessionStorage.getItem('al_mooc_opening') === '1' && now - Number(sessionStorage.getItem('al_mooc_open_at') || 0) < 15000) {
      setBadge('自动化指令 · 正在打开课程内容…', 'warn');
      return 'opening';
    }
    const cont = [...document.querySelectorAll('a')].find((a) => {
      const t = (a.innerText || '').replace(/\s+/g, '');
      return t.includes('继续学习') && (a.href || '').includes('/content/');
    });
    if (!cont) {
      setBadge('自动化指令 · 等待课程目录加载…', 'warn');
      return 'waiting-list';
    }
    sessionStorage.setItem('al_mooc_opening', '1');
    sessionStorage.setItem('al_mooc_open_at', String(now));
    cont.click();
    setBadge('自动化指令 · 正在打开课程内容…', 'warn');
    return 'open-content';
  }

  if (!isContent) {
    setBadge('自动化指令 · 请打开中国大学MOOC课程', 'warn');
    return 'nopage';
  }

  // 内容页：从未完成项开始，不强制回到第一讲。
  const init = sessionStorage.getItem('al_mooc_init') || 'chapter-menu';
  if (init !== 'done') {
    return handleInit();
  }

  // 随堂测试不是视频/文档：不答题、不提交，直接跳到下一项或下一节。
  const selectedTab = selectedTabButton();
  if (selectedTab && assessmentTab(selectedTab)) {
    const all = allTabButtons();
    const idx = all.indexOf(selectedTab);
    const next = all.slice(idx + 1).find((b) => !assessmentTab(b) && !isComplete(b));
    const before = all.slice(0, idx).find((b) => !assessmentTab(b) && !isComplete(b));
    const target = next || before;
    if (target) {
      target.click();
      setBadge('自动化指令 · 已跳过随堂测试', 'warn');
      return 'skip-test';
    }
    setBadge('自动化指令 · 随堂测试已跳过，进入下一节…', 'warn');
    return advance();
  }

  const cur = currentTab();
  if (!cur) {
    const allTabs = [...document.querySelectorAll('button[role="tab"]')];
    if (allTabs.length > 0) return advance();
    setBadge('自动化指令 · 正在载入本节内容…', 'warn');
    return 'waiting-tabs';
  }

  const label = tabLabel(cur);
  if (isComplete(cur)) {
    const r = clickNextIncomplete(cur);
    if (r === 'next') return 'next';
    if (courseCompleted()) {
      setBadge('自动化指令 · 该课程已经全部完成');
      return 'all-complete';
    }
    return advance();
  }

  const isVideo = /^视频/.test(label) || !!cur.querySelector('[data-lesson-type-icon="video"]');
  const isQuizOrTalk = /(测验|讨论)/.test(label);

  if (isQuizOrTalk) {
    const r = clickNextIncomplete(cur);
    if (r === 'next') return 'next';
    return advance();
  }

  if (isVideo) {
    if (!C.video) {
      const r = clickNextIncomplete(cur);
      if (r === 'next') return 'next';
      return advance();
    }
    return handleVideo(cur);
  }

  if (!C.doc) {
    const r = clickNextIncomplete(cur);
    if (r === 'next') return 'next';
    return advance();
  }

  return handleDoc(cur);
})()
