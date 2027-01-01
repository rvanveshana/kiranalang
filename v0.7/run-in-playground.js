(function () {
  function initPlaygroundButtons() {
    const sel = document.getElementById('kirana-version-select');
    const base = sel && sel.dataset.currentBase
      ? sel.dataset.currentBase.replace(/\/$/, '')
      : (window.location.pathname.startsWith('/kiranalang/dev') ? '/kiranalang/dev' : (window.location.pathname.startsWith('/kiranalang') ? '/kiranalang' : ''));
    const blocks = document.querySelectorAll('figure.frame pre[data-language="kirana"], figure.frame pre[data-language="kiranalang"], figure.frame pre[data-language="krn"]');
    blocks.forEach((pre) => {
      const code = (pre.innerText || pre.textContent || '').trim();
      if (!code || code.includes('...') || code.includes('risky_call(') || code.includes('@decorator_expr') || code.includes('from utils.helpers') || code.includes('compute = add_ten')) {
        return;
      }
      const needsNative =
        /\bkirana\.(http|files|ffi|process)\b/.test(code) ||
        /\b(async|await|asama|kaayu|ಅಸಮ|ಕಾಯು|channel|send|receive)\b/.test(code) ||
        code.includes('libext.so');

      const figure = pre.closest('figure.frame');
      if (!figure || figure.querySelector('.kirana-run-btn')) return;

      const btn = document.createElement(needsNative ? 'span' : 'button');
      btn.className = needsNative ? 'kirana-native-badge' : 'kirana-run-btn';
      if (needsNative) {
        btn.textContent = 'Native CLI';
        btn.title = 'Uses OS threads, sockets, files, or FFI — run locally with `kirana run`';
      } else {
        btn.type = 'button';
        btn.textContent = '▶ Run in Playground';
        btn.title = 'Open and run this example live in the browser WASM playground';
        btn.addEventListener('click', () => {
          let profile = 'en';
          const firstLine = code.split('\n')[0].trim();
          if (firstLine === '# kirana: language=knu') profile = 'knu';
          else if (firstLine === '# kirana: language=kn') profile = 'kn';
          const encoded = btoa(unescape(encodeURIComponent(JSON.stringify({ profile, code: code + '\n' }))));
          window.open(`${base}/playground/#code=${encoded}`, '_blank', 'noopener');
        });
      }
      figure.style.position = 'relative';
      figure.appendChild(btn);
    });
  }

  function initSidebarScrollPersistence() {
    const sb = document.getElementById('starlight__sidebar') || document.querySelector('nav.sidebar .sidebar-pane');
    if (!sb) return;
    const KEY = 'kirana_sidebar_scroll';
    const saved = sessionStorage.getItem(KEY);
    if (saved !== null) {
      sb.scrollTop = parseInt(saved, 10) || 0;
    }
    const active = sb.querySelector('a[aria-current="page"]');
    if (active) {
      const sr = sb.getBoundingClientRect();
      const ar = active.getBoundingClientRect();
      if (ar.top < sr.top || ar.bottom > sr.bottom) {
        active.scrollIntoView({ block: 'center', behavior: 'instant' });
      }
    }
    const save = () => {
      try { sessionStorage.setItem(KEY, String(sb.scrollTop)); } catch (_) {}
    };
    sb.addEventListener('scroll', save, { passive: true });
    sb.querySelectorAll('a').forEach((a) => a.addEventListener('click', save));
  }

  function initAll() {
    initPlaygroundButtons();
    initSidebarScrollPersistence();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initAll);
  } else {
    initAll();
  }
})();
