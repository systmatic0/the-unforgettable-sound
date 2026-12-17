// Press L (when not typing) to open/close lyrics. This just presses
// Spotify's own lyrics button; custom.css (section 8) notices the lyrics
// panel and swaps it in for the queue.
document.addEventListener("keydown", (e) => {
  if (e.key !== "l" && e.key !== "L") return;
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  const t = e.target;
  if (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName)) return;
  const b = document.querySelector('[data-testid="lyrics-button"]');
  if (!b || b.disabled || b.getAttribute("aria-disabled") === "true") return;  // no lyrics for this song
  e.preventDefault();
  e.stopPropagation();
  b.click();
}, true);
