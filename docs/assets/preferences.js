(() => {
  const root = document.documentElement;
  const key = 'tinysnip.';
  const read = name => {
    try { return localStorage.getItem(key + name); } catch { return null; }
  };
  const value = (name, allowed) => {
    const saved = read(name);
    return allowed.includes(saved) ? saved : 'auto';
  };
  let language = value('language', ['en','zh']);
  let theme = value('theme', ['light','dark']);
  const apply = () => {
    const preferred = (navigator.languages?.[0] || navigator.language || 'en').toLowerCase();
    const lang = language === 'auto' ? (/^zh(?:-|$)/.test(preferred) ? 'zh' : 'en') : language;
    root.dataset.lang = lang;
    root.lang = lang === 'zh' ? 'zh-Hans' : 'en';
    root.dataset.theme = theme;
    document.title = lang === 'zh' ? 'TinySnip · 截下来，标清楚' : 'TinySnip — Screenshot, mark up, move on';
    document.querySelectorAll('[data-en]').forEach(element => {
      if (element.tagName === 'IMG') element.alt = element.dataset[lang];
      else element.textContent = element.dataset[lang];
    });
    document.querySelectorAll('[data-img-zh]').forEach(element => {
      const attr = element.tagName === 'IMG' ? 'src' : 'href';
      if (!element.dataset.imgEn) element.dataset.imgEn = element.getAttribute(attr);
      const localized = lang === 'zh' ? element.dataset.imgZh : element.dataset.imgEn;
      if (element.getAttribute(attr) !== localized) element.setAttribute(attr, localized);
    });
    const languageSelect = document.getElementById('language');
    const themeSelect = document.getElementById('theme');
    languageSelect?.setAttribute('aria-label', lang === 'zh' ? '语言' : 'Language');
    themeSelect?.setAttribute('aria-label', lang === 'zh' ? '外观' : 'Theme');
  };
  apply();
  document.addEventListener('DOMContentLoaded', () => {
    for (const [name, current, update] of [
      ['language', language, v => { language = v; }],
      ['theme', theme, v => { theme = v; }]
    ]) {
      const select = document.getElementById(name);
      select.value = current;
      select.addEventListener('change', () => {
        update(select.value);
        try { localStorage.setItem(key + name, select.value); } catch { /* storage unavailable */ }
        apply();
      });
    }
    apply();
    document.querySelector('.prefs').hidden = false;
  });
  window.addEventListener('languagechange', apply);
})();
