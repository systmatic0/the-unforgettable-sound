// Disable the right-click menu on songs (queue rows and track lists).
// Runs in the capture phase on window, before Spotify's own handler.
window.addEventListener("contextmenu", (e) => {
  const t = e.target;
  if (t instanceof Element && t.closest('[role="row"], [data-testid="tracklist-row"]')) {
    e.preventDefault();
    e.stopImmediatePropagation();
  }
}, true);
