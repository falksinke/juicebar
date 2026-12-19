'use strict';
// Appearance: follows the system until you pick Light or Dark; the choice is remembered in this browser.
(() => {
  const KEY = 'juiceweb.theme';
  const order = ['system', 'light', 'dark'];
  const apply = t => { if (t === 'system') document.documentElement.removeAttribute('data-theme'); else document.documentElement.dataset.theme = t; };
  let theme = localStorage.getItem(KEY) || 'system';
  if (!order.includes(theme)) theme = 'system';
  apply(theme);
  const stroke = d => `<span data-icon="theme"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">${d}</svg></span>`;
  const icons = {
    system: stroke('<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M12 16v4"/>'),
    light: stroke('<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/>'),
    dark: stroke('<path d="M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z"/>'),
  };
  const label = { system: 'Appearance: match system', light: 'Appearance: light', dark: 'Appearance: dark' };
  addEventListener('DOMContentLoaded', () => {
    const btn = document.getElementById('theme-btn');
    if (!btn) return;
    const paint = () => { btn.innerHTML = icons[theme]; btn.title = label[theme] + ' (click to change)'; btn.setAttribute('aria-label', label[theme]); };
    paint();
    btn.addEventListener('click', () => {
      theme = order[(order.indexOf(theme) + 1) % order.length];
      localStorage.setItem(KEY, theme); apply(theme); paint();
    });
  });
  // theme-color for the browser chrome follows the page
  addEventListener('DOMContentLoaded', () => {
    const sync = () => {
      const dark = theme === 'dark' || (theme === 'system' && matchMedia('(prefers-color-scheme: dark)').matches);
      for (const m of document.querySelectorAll('meta[name="theme-color"]')) m.content = dark ? '#18181b' : '#ffffff';
    };
    sync(); document.getElementById('theme-btn')?.addEventListener('click', sync);
  });
})();
