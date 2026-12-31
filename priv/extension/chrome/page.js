// On Pinchfork's own pages: says the extension is there, and passes on the page's buttons
document.documentElement.dataset.cookieExtension = chrome.runtime.getManifest().version

document.addEventListener('pinchfork:sync-cookies', ({ detail }) => {
  const confirm = typeof detail === 'string' ? detail : undefined
  chrome.runtime.sendMessage({ type: 'sync', confirm }).catch(() => {})
})
