const TEXTS = {
  ok: 'Pinchfork has your current YouTube cookies.',
  signed_out:
    "You're signed out of YouTube in this browser. Pinchfork keeps the last cookies it got.",
  confirm: 'Pinchfork has nothing from this browser yet.',
  other_account:
    "This browser is on another YouTube account. Its cookies weren't sent, and Pinchfork keeps the ones it has.",
  unknown_account:
    "YouTube didn't say which account this is, so nothing was sent. It tries again by itself.",
  changing: 'You just switched accounts. It checks again in a moment.',
  unlinked:
    'Pinchfork has unlinked this extension. Download it again from Settings › YouTube Access, or remove it.',
  unreachable: "Can't reach Pinchfork. It tries again by itself.",
  refused: "Pinchfork couldn't use the cookies. Sign out of YouTube and back in, then try again."
}

const byId = (id) => document.getElementById(id)
const buttons = ['sync', 'test', 'yes', 'no'].map(byId)
const result = byId('result')
let browserEmail = null

const fill = (id, text) => {
  byId(id).hidden = !text
  byId(id).querySelector('strong').textContent = text || ''
}

// `account` is the one Pinchfork uses, `browser` the one this browser is on
const show = ({ state, at, newest, account, browser } = {}) => {
  const asking = ['confirm', 'other_account'].includes(state) && browser?.email
  const here = [browser?.email, browser?.channel].filter(Boolean).join(' · ')
  browserEmail = browser?.email

  fill('account', asking ? null : account)
  byId('ask').hidden = !asking

  if (asking) {
    byId('question').textContent = account
      ? 'Switch Pinchfork to another account?'
      : 'Use cookies from this account?'
    fill('leaving', account)
    fill('going', here)
    byId('going').firstChild.textContent = account ? 'To ' : ''
    byId('yes').textContent = account ? 'Switch' : 'Use this account'
    byId('no').hidden = !account
  }

  const version = chrome.runtime.getManifest().version
  const time = at ? ` Last update: ${new Date(at).toLocaleString()}.` : ''
  const update =
    newest && newest !== version ? ' There is a newer version in Settings › YouTube Access.' : ''

  byId('status').textContent = (TEXTS[state] || 'Not sent yet.') + time + update
  byId('sync').textContent = state === 'signed_out' ? 'Sign in to YouTube' : 'Update now'
}

chrome.storage.local.get('status').then(({ status }) => show(status))

fetch(chrome.runtime.getURL('config.json'))
  .then((response) => response.json())
  .then(({ address }) => (byId('address').textContent = `Sends only to ${address}`))

const busy = async (work) => {
  buttons.forEach((button) => (button.disabled = true))
  result.textContent = ''
  try {
    await work()
  } catch {
    result.textContent = "✗ That didn't work. Try again."
  }
  buttons.forEach((button) => (button.disabled = false))
}

const sync = (confirm) =>
  busy(async () => show(await chrome.runtime.sendMessage({ type: 'sync', confirm })))

byId('sync').addEventListener('click', () => sync())
byId('yes').addEventListener('click', () => sync(browserEmail))
byId('no').addEventListener('click', () => window.close())

byId('test').addEventListener('click', () =>
  busy(async () => {
    result.textContent = 'Testing…'
    const answer = await chrome.runtime.sendMessage({ type: 'test' })
    show(answer.status)

    // When there's nothing to test, the text above says why
    if (answer.result) {
      result.textContent = `${answer.result.works ? '✓' : '✗'} ${answer.result.text}`
    } else {
      result.textContent =
        answer.result === null ? "✗ Pinchfork couldn't run the test. Try again." : ''
    }
  })
)
