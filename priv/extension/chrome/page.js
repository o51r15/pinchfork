// On Pinchfork's own pages: says the extension is there, and passes on the "Update now" button
document.documentElement.dataset.cookieExtension = chrome.runtime.getManifest().version

document.addEventListener('pinchfork:sync-cookies', () => {
  chrome.runtime.sendMessage('sync').catch(() => {})
})
