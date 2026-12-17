// Paint the app window's title bar with the skin background (--wa-bg from
// custom.css), so it blends into the page. Follows light/dark mode.
(() => {
  const FALLBACK = { light: "#c9d5fb", dark: "#13152a" };
  const dark = matchMedia("(prefers-color-scheme: dark)");

  function wanted() {
    const el = document.querySelector('[data-testid="root"] > div:has(> #main-view)');
    const v = el && getComputedStyle(el).getPropertyValue("--wa-bg").trim();
    return v || (dark.matches ? FALLBACK.dark : FALLBACK.light);
  }

  function apply() {
    const color = wanted();
    const metas = document.querySelectorAll('meta[name="theme-color"]');
    if (metas.length === 1 && metas[0].content === color && !metas[0].media) return;
    metas.forEach((m) => m.remove());
    const m = document.createElement("meta");
    m.name = "theme-color";
    m.content = color;
    document.head.appendChild(m);
  }

  // Spotify sets its own theme-color; re-apply whenever the page changes it.
  new MutationObserver(apply).observe(document.documentElement, {
    childList: true, subtree: true, attributes: true, attributeFilter: ["content"],
  });
  dark.addEventListener("change", apply);
  document.addEventListener("DOMContentLoaded", apply);
})();
