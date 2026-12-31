const TEXTS = {
  ok: 'Pinchfork has your current YouTube cookies.',
  signed_out:
    "You're signed out of YouTube in this browser. Pinchfork keeps the last cookies it got.",
  unlinked:
    'Pinchfork has unlinked this extension. Download it again from Settings › YouTube Access, or remove it.',
  unreachable: "Can't reach Pinchfork. It tries again by itself.",
  refused: "Pinchfork couldn't use the cookies. Sign out of YouTube and back in, then try again."
}

const status = document.getElementById('status')
const button = document.getElementById('sync')

const show = ({ state, at, newest } = {}) => {
  const version = chrome.runtime.getManifest().version
  const time = at ? ` Last update: ${new Date(at).toLocaleString()}.` : ''
  const update =
    newest && newest !== version ? ' There is a newer version in Settings › YouTube Access.' : ''

  status.textContent = (TEXTS[state] || 'Not sent yet.') + time + update
  button.textContent = state === 'signed_out' ? 'Sign in to YouTube' : 'Update now'
}

chrome.storage.local.get('status').then(({ status }) => show(status))

fetch(chrome.runtime.getURL('config.json'))
  .then((response) => response.json())
  .then(
    ({ address }) => (document.getElementById('address').textContent = `Sends only to ${address}`)
  )

button.addEventListener('click', async () => {
  button.disabled = true
  show(await chrome.runtime.sendMessage('sync'))
  button.disabled = false
})
