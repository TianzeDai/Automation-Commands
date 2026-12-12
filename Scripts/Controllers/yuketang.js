/*
 * 雨课堂自动续播控制器
 * 由 AppleScript 每 2 秒注入执行一次，不依赖页面里的 setInterval。
 * 返回状态码：playing / resumed / advanced / done / waiting / opened / dismissed / nopage
 */
(() => {
  'use strict';

  const BADGE_ID = 'ykt-auto-continue-badge';
  const S = (window.__yktAutoContinueState ||= {
    url: location.href,
    endedAt: 0,
    nextClickedAt: 0,
    playAttemptAt: 0,
    playError: '',
    courseClicked: false,
    courseClickedAt: 0,
    lastTime: -1,
    lastTimeAt: 0,
    speedAttemptAt: 0
  });

  // 页面在播放器里切换下一节时 URL 会变化，重置本节的判断状态。
  if (S.url !== location.href) {
    S.url = location.href;
    S.endedAt = 0;
    S.nextClickedAt = 0;
    S.playAttemptAt = 0;
    S.playError = '';
    S.courseClicked = false;
    S.courseClickedAt = 0;
    S.lastTime = -1;
    S.lastTimeAt = 0;
    S.speedAttemptAt = 0;
  }

  const now = Date.now();
  const path = location.pathname || '';

  const loginBody = /扫码登录|账号登录|密码登录|微信快捷登录/.test(document.body ? document.body.innerText : '');
  if (/\/web\/?\?next=|\/login|passport|\/signin/i.test(location.href) || loginBody) {
    setBadge('雨课堂续播 · 等待登录…', 'warn');
    return 'login-required';
  }

  // The new Changjiang course page is a learning log. Select the unfinished
  // filter, expand sections, and open the first unfinished learning unit before
  // the legacy video-page controller takes over.
  if (/\/studentLog\//.test(path)) {
    const navText = (el) => (el.innerText || '').trim();
    const pendingTab = [...document.querySelectorAll('.rain-tabs__nav-item-text')]
      .find((el) => navText(el) === '未完成');
    if (pendingTab && !pendingTab.closest('.rain-tabs__nav-item--active')) {
      pendingTab.click();
      return 'filter-incomplete';
    }
    const expands = [...document.querySelectorAll('span')].filter((el) => navText(el) === '展开');
    if (expands.length) {
      expands.forEach((el) => { try { el.click(); } catch (_) {} });
      return 'expand-log';
    }
    const item = [...document.querySelectorAll('section,div,li,a')].find((el) => {
      const t = navText(el);
      if (t.includes('已完成') || t.includes('考试') || t.includes('得分') || t.includes('已读') || t.includes('未读')) return false;
      const href = (el.querySelector('svg use')?.getAttribute('xlink:href') || '').toLowerCase();
      return t.includes('考核截止时间')
        && (href.includes('shipin') || href.includes('video') || t.includes('视频') || t.includes('学习单元'));
    });
    if (item) {
      const target = item.querySelector('h2') || item.closest('.activity__wrap') || item.closest('a') || item;
      target.click();
      return 'open-unit';
    }
    return 'all-complete';
  }
  const C = window.__AL_CONFIG || {};
  const nativeRates = [1, 1.25, 1.5, 2];
  const requested = Number(C.speed) || 1;
  const speed = nativeRates.includes(requested)
    ? requested
    : (requested > 1.5 ? 2 : 1.5);

  const fmt = (seconds) => {
    if (!Number.isFinite(seconds) || seconds < 0) return '--:--';
    const total = Math.floor(seconds);
    const s = total % 60;
    const m = Math.floor(total / 60) % 60;
    const h = Math.floor(total / 3600);
    const mm = String(m).padStart(2, '0');
    const ss = String(s).padStart(2, '0');
    return h > 0 ? `${h}:${mm}:${ss}` : `${m}:${ss}`;
  };

  const isVisible = (el) => {
    if (!el) return false;
    const style = getComputedStyle(el);
    if (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') return false;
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
        'position:fixed',
        'right:18px',
        'bottom:18px',
        'z-index:2147483647',
        'padding:8px 12px',
        'border-radius:999px',
        'background:rgba(17,24,39,.92)',
        'color:#fff',
        'font:12px/1.45 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif',
        'box-shadow:0 6px 20px rgba(0,0,0,.28)',
        'pointer-events:none',
        'max-width:min(520px,calc(100vw - 36px))',
        'white-space:nowrap',
        'overflow:hidden',
        'text-overflow:ellipsis',
        'letter-spacing:0'
      ].join('!important;') + '!important;';
      (document.documentElement || document.body).appendChild(b);
    }
    b.textContent = text;
    b.style.background = tone === 'warn' ? 'rgba(146,64,14,.95)' : 'rgba(17,24,39,.92)';
  };

  const dismissContinueDialog = () => {
    const roots = Array.from(document.querySelectorAll(
      '.el-dialog__wrapper, .el-message-box__wrapper, [role="dialog"]'
    ));
    for (const root of roots) {
      if (!isVisible(root)) continue;
      const text = (root.innerText || '').replace(/\s+/g, ' ');
      if (!/(继续学习|继续观看|继续播放|我知道了)/.test(text)) continue;
      const buttons = Array.from(root.querySelectorAll(
        'button, .el-button, .el-message-box__btns a, [role="button"]'
      ));
      const btn = buttons.find((el) => {
        const t = (el.innerText || '').trim();
        return /^(继续学习|继续观看|继续播放|我知道了)$/.test(t) && isVisible(el);
      });
      if (btn) {
        btn.click();
        setBadge('雨课堂续播 · 已点击“继续学习”', 'warn');
        return true;
      }
    }
    return false;
  };

  const applySpeed = (video) => {
    if (!video) return false;
    const button = document.querySelector('xt-speedbutton');
    const label = document.querySelector('xt-speedvalue');
    const li = button && button.querySelector(`li[data-speed="${speed}"]`);
    if (!button || !label || !li) return false;
    const shown = Number((label.innerText || '').replace(/[^0-9.]/g, ''));
    if (Math.abs(video.playbackRate - speed) < 0.01 && Math.abs(shown - speed) < 0.01) return true;
    if (S.speedAttemptAt && now - S.speedAttemptAt < 1800) return false;
    S.speedAttemptAt = now;

    // 使用雨课堂播放器自带的倍速菜单，不改写 video.playbackRate。
    // 菜单本身依赖鼠标悬停显示；先临时展开菜单，再走播放器自己的 li 点击处理。
    const list = button.querySelector('xt-speedlist');
    if (!list) return false;
    list.style.display = 'block';
    list.style.opacity = '1';
    const b = button.getBoundingClientRect();
    button.dispatchEvent(new MouseEvent('mousemove', {
      bubbles: true, cancelable: true, view: window,
      clientX: b.left + b.width / 2 + 8, clientY: b.top + b.height / 2
    }));
    const l = li.getBoundingClientRect();
    if (l.width < 1 || l.height < 1) {
      list.style.display = '';
      list.style.opacity = '';
      return false;
    }
    const point = {
      bubbles: true, cancelable: true, view: window,
      clientX: l.left + l.width / 2, clientY: l.top + l.height / 2
    };
    li.dispatchEvent(new MouseEvent('mousemove', point));
    li.dispatchEvent(new MouseEvent('click', point));
    setTimeout(() => li.dispatchEvent(new MouseEvent('click', point)), 180);
    setTimeout(() => {
      list.style.display = '';
      list.style.opacity = '';
    }, 900);
    return true;
  };

  const findVideo = () => {
    const videos = Array.from(document.querySelectorAll('video')).filter((v) => {
      const r = v.getBoundingClientRect();
      return r.width > 80 && r.height > 45 && Number.isFinite(v.duration) && v.duration > 1;
    });
    videos.sort((a, b) => {
      const ra = a.getBoundingClientRect();
      const rb = b.getBoundingClientRect();
      return rb.width * rb.height - ra.width * ra.height;
    });
    return videos[0] || null;
  };

  const getActiveTitle = () => {
    const active = document.querySelector('.leaf-item.is-active');
    if (!active) return '';
    const t = active.querySelector('.leaf-item-title');
    return ((t ? t.innerText : active.innerText) || '').replace(/\s+/g, ' ').trim();
  };

  const getUnitCompletion = () => {
    const box = document.querySelector('.learning-space-control-unit');
    const m = ((box && box.innerText) || '').match(/完成度[：:]\s*(\d+(?:\.\d+)?)\s*%/);
    return m ? Number(m[1]) : null;
  };

  const goNextVideo = () => {
    const nextButton = Array.from(document.querySelectorAll('button, a, [role="button"], span, div'))
      .filter((el) => {
        const t = (el.innerText || '').replace(/\s+/g, ' ').trim();
        const a = (el.getAttribute && el.getAttribute('aria-label') || '').trim();
        return /^(下一节|下一讲|下一个|下一视频)(\s*→)?$/.test(t) || /下一节|下一讲|下一视频/.test(a);
      })
      .filter((el) => isVisible(el) && !el.disabled && el.getAttribute('aria-disabled') !== 'true')
      .sort((a, b) => a.getBoundingClientRect().width * a.getBoundingClientRect().height - b.getBoundingClientRect().width * b.getBoundingClientRect().height)[0];
    if (nextButton) { nextButton.click(); return 'clicked'; }
    const items = Array.from(document.querySelectorAll('.leaf-item'));
    const idx = items.findIndex((el) => el.classList.contains('is-active'));
    if (idx < 0) return 'none';
    for (let i = idx + 1; i < items.length; i++) {
      const tag = items[i].querySelector('.leaf-item-tag');
      const tagText = tag ? (tag.innerText || '').trim() : '';
      if (tagText && !tagText.includes('视频')) continue;
      items[i].click();
      return 'clicked';
    }
    return 'done';
  };

  const openFirstCourseItem = () => {
    // 点击目录会打开新标签页。给新标签页 30 秒加载时间，避免重复打开。
    if (S.courseClicked && now - S.courseClickedAt < 30000) return 'cooldown';

    const all = Array.from(document.querySelectorAll('.chapter-list .leaf-detail'))
      .filter((el) => (((el.querySelector('.title') || el).innerText || '').trim().length > 0));
    if (!all.length) return 'none';

    const videoItems = all.filter((el) => el.querySelector('.icon--shipin'));
    if (!videoItems.length) return 'novideo';
    const pool = videoItems;
    const target = pool.find((el) => {
      const text = (el.innerText || '').replace(/\s+/g, ' ');
      return !/已完成|100%/.test(text);
    });
    if (!target) return 'done';

    S.courseClicked = true;
    S.courseClickedAt = now;
    target.click();
    return 'clicked';
  };

  const onCoursePage = /\/pro\/lms\/[^/]+\/\d+\/studycontent/.test(path);
  const onVideoPage = /\/lms-graph\/\d+\/video\//.test(path);

  // 防挂机弹窗通常只阻挡播放；只点“继续学习/我知道了”，不碰答题和提交按钮。
  if (dismissContinueDialog()) return 'dismissed';

  if (onCoursePage) {
    if (!document.querySelector('.leaf-detail')) {
      const reloadKey = 'ykt_course_reload_' + location.pathname;
      const last = Number(sessionStorage.getItem(reloadKey) || 0);
      if (!last || now - last > 8000) {
        sessionStorage.setItem(reloadKey, String(now));
        setBadge('雨课堂续播 · 刷新课程目录…', 'warn');
        location.reload();
        return 'course-reload';
      }
      setBadge('雨课堂续播 · 等待课程目录加载…', 'warn');
      return 'waiting';
    }

    const hasVideoItem = Array.from(document.querySelectorAll('.leaf-detail'))
      .some((el) => !!el.querySelector('.icon--shipin'));
    const continueButton = hasVideoItem ? Array.from(document.querySelectorAll('button, a, [role="button"], span, div'))
      .filter((el) => {
        const t = (el.innerText || '').replace(/\s+/g, ' ').trim();
        return /^(继续学习|继续观看)(\s*→)?$/.test(t) && isVisible(el);
      })
      .sort((a, b) => a.getBoundingClientRect().width * a.getBoundingClientRect().height - b.getBoundingClientRect().width * b.getBoundingClientRect().height)[0] : null;
    if (continueButton) {
      continueButton.click();
      setBadge('雨课堂续播 · 正在继续上次学习…', 'warn');
      return 'opened';
    }

    const r = openFirstCourseItem();
    if (r === 'clicked') {
      setBadge('雨课堂续播 · 正在打开第一节视频…', 'warn');
      return 'opened';
    }
    if (r === 'done') {
      setBadge('雨课堂续播 · 课程已全部完成');
      return 'done';
    }
    if (r === 'novideo') {
      setBadge('雨课堂续播 · 该课程没有可自动播放的视频', 'warn');
      return 'novideo';
    }
    if (r === 'cooldown') {
      setBadge('雨课堂续播 · 等待视频页打开…', 'warn');
      return 'opened';
    }
    setBadge('雨课堂续播 · 未找到可播放的课程条目', 'warn');
    return 'waiting';
  }

  const v = findVideo();
  if (!v) {
    if (onVideoPage) {
      setBadge('雨课堂续播 · 正在载入视频…', 'warn');
      return 'waiting';
    }
    setBadge('雨课堂续播 · 请打开雨课堂视频页面', 'warn');
    return 'nopage';
  }

  if (C.paused) {
    try { v.pause(); } catch (_) {}
    setBadge('雨课堂续播 · 已暂停', 'warn');
    return 'paused';
  }

  applySpeed(v);

  const title = getActiveTitle();
  const unitId = new URL(location.href).searchParams.get('node_id') || location.pathname;
  const ticket = unitId + '_' + title;
  const finishedKey = 'ykt_finished_' + ticket;
  const endKey = 'ykt_end_' + ticket;
  const reloadKey = 'ykt_completion_reload_' + ticket;
  const completion = getUnitCompletion();
  const activeLeaf = document.querySelector('.leaf-item.is-active');
  const leafDone = !!(activeLeaf && /已完成|100%/.test(activeLeaf.innerText || ''));
  const markedComplete = (completion !== null && completion >= 99) || leafDone;
  if (sessionStorage.getItem(finishedKey)) {
    // A site player may reset itself to 0 and start looping. Once this unit
    // has ended, never play it again from the beginning.
    try { v.pause(); } catch (_) {}
    if (markedComplete) {
      const r = goNextVideo();
      if (r === 'clicked') {
        setBadge('雨课堂续播 · 已确认完成，打开下一节…', 'warn');
        return 'advanced';
      }
      setBadge('雨课堂续播 · 已确认完成，未找到下一节', 'warn');
      return 'done';
    }
    const endedAt = Number(sessionStorage.getItem(endKey) || 0);
    if (!endedAt) sessionStorage.setItem(endKey, String(now));
    const reloadAt = Number(sessionStorage.getItem(reloadKey) || 0);
    if (!reloadAt && endedAt && now - endedAt >= 6000) {
      sessionStorage.setItem(reloadKey, String(now));
      setBadge('雨课堂续播 · 未出现完成标记，刷新页面检查…', 'warn');
      location.reload();
      return 'completion-reload';
    }
    if (reloadAt && now - reloadAt >= 2500) {
      const skipKey = 'ykt_skip_missing_' + ticket;
      if (!sessionStorage.getItem(skipKey)) {
        sessionStorage.setItem(skipKey, '1');
        setBadge('雨课堂续播 · 刷新后仍没有完成标记，准备跳过…', 'warn');
        return 'completion-missing';
      }
      const r = goNextVideo();
      if (r === 'clicked') {
        setBadge('雨课堂续播 · 已跳过无标记视频，打开下一个…', 'warn');
        return 'advanced';
      }
      if (r === 'done') {
        setBadge('雨课堂续播 · 已跳过无标记视频，没有下一节');
        return 'done';
      }
      setBadge('雨课堂续播 · 已跳过无标记视频，等待下一节…', 'warn');
      return 'finished-no-next';
    }
    setBadge('雨课堂续播 · 等待平台完成标记…', 'warn');
    return 'completion-wait';
  }
  const d = v.duration;
  const ct = v.currentTime;
  const label = `雨课堂续播 · ${title ? title + ' · ' : ''}${fmt(ct)} / ${fmt(d)} · ${speed}×`;

  if (v.ended || (Number.isFinite(d) && d > 5 && ct >= d - 0.8)) {
    sessionStorage.setItem(finishedKey, '1');
    if (!sessionStorage.getItem(endKey)) sessionStorage.setItem(endKey, String(now));
    if (!S.endedAt) {
      S.endedAt = now;
      setBadge('雨课堂续播 · 本节结束，准备下一节…', 'warn');
      return 'ended';
    }
    if (now - S.endedAt < 3500) {
      setBadge('雨课堂续播 · 等待平台自动跳转…', 'warn');
      return 'ended-wait';
    }

    const completion = getUnitCompletion();
    if (completion !== null && completion < 99 && now - S.endedAt < 3000) {
      setBadge(`雨课堂续播 · 平台完成度 ${completion}% · 等待同步…`, 'warn');
      return 'ended-wait';
    }

    if (S.nextClickedAt && now - S.nextClickedAt < 6000) {
      setBadge('雨课堂续播 · 正在打开下一节…', 'warn');
      return 'advancing';
    }
    const r = goNextVideo();
    if (r === 'done') {
      setBadge('雨课堂续播 · 已到最后一个视频');
      return 'done';
    }
    if (r === 'clicked') {
      S.nextClickedAt = now;
      setBadge('雨课堂续播 · 正在打开下一节…', 'warn');
      return 'advanced';
    }
    setBadge('雨课堂续播 · 未找到下一节', 'warn');
    return 'done';
  }

  if (v.paused) {
    if (now - S.playAttemptAt < 4000) {
      setBadge('雨课堂续播 · 等待播放…', 'warn');
      return 'paused-wait';
    }
    S.playAttemptAt = now;

    const wasMuted = v.muted;
    let p;
    try {
      p = v.play();
    } catch (e) {
      S.playError = String(e);
    }

    // Safari 偶尔会拦截带声音的自动播放：先静音播放，再恢复原来的静音状态。
    if (p && typeof p.then === 'function') {
      p.then(() => {
        applySpeed(v);
        setTimeout(() => applySpeed(v), 600);
      }).catch(() => {});
    }
    if (p && typeof p.catch === 'function') {
      p.catch((err) => {
        S.playError = String(err);
        if (!wasMuted) {
          try {
            v.muted = true;
            const p2 = v.play();
            if (p2 && typeof p2.then === 'function') {
              p2.then(() => {
                setTimeout(() => {
                  try { v.muted = wasMuted; } catch (_) {}
                }, 1200);
              }).catch((err2) => {
                S.playError = String(err2);
              });
            }
          } catch (e2) {
            S.playError = String(e2);
          }
        }
      });
    }

    setBadge(`雨课堂续播 · 正在继续播放… · ${speed}×`, 'warn');
    return 'resumed';
  }

  if (v.readyState < 3 && now - S.lastTimeAt > 15000) {
    setBadge(label + ' · 缓冲中…');
    return 'buffering';
  }

  if (S.lastTime >= 0 && Math.abs(ct - S.lastTime) < 0.05 && now - S.lastTimeAt > 20000) {
    try { v.play(); } catch (_) {}
    S.lastTimeAt = now;
    setBadge(label + ' · 正在恢复播放…', 'warn');
    return 'stalled';
  }

  if (ct !== S.lastTime) {
    S.lastTime = ct;
    S.lastTimeAt = now;
  }

  setBadge(label);
  return 'playing';
})()
