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
const testButton = document.getElementById('test')
const accountLine = document.getElementById('account')
const result = document.getElementById('result')

const show = ({ state, at, newest, account } = {}) => {
  const from = [account?.email, account?.channel].filter(Boolean).join(' · ')
  accountLine.hidden = !from
  accountLine.querySelector('strong').textContent = from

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

const busy = async (work) => {
  button.disabled = testButton.disabled = true
  result.textContent = ''
  try {
    await work()
  } catch {
    result.textContent = "✗ That didn't work. Try again."
  }
  button.disabled = testButton.disabled = false
}

button.addEventListener('click', () =>
  busy(async () => show(await chrome.runtime.sendMessage('sync')))
)

testButton.addEventListener('click', () =>
  busy(async () => {
    result.textContent = 'Testing…'
    const answer = await chrome.runtime.sendMessage('test')
    show(answer.status)

    // When they couldn't be sent, the text above says why
    if (answer.status.state !== 'ok') result.textContent = ''
    else if (!answer.result) result.textContent = "✗ Pinchfork couldn't run the test. Try again."
    else result.textContent = `${answer.result.works ? '✓' : '✗'} ${answer.result.text}`
  })
)
