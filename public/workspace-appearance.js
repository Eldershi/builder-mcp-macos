// Pick the desktop layout before the browser parses the editor controls.
if (window.isTauri && navigator.platform.startsWith('Mac')) {
  document.documentElement.classList.add('mac-studio', 'studio-starting');
}
