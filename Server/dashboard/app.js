const $ = id => document.getElementById(id)
const element = (tag, text, cls = '') => {
  const node = document.createElement(tag)
  node.textContent = text
  node.className = cls
  return node
}
let key = '', state, timer, busy = false
$('host').textContent = location.host
function online(ok) {
  $('status').textContent = ok ? 'Online' : 'Offline'
  $('status').classList.toggle('online', ok)
}
function message(text) {
  $('message').textContent = text
  clearTimeout(timer)
  timer = setTimeout(() => $('message').textContent = '', 3500)
}
function logout() {
  key = ''
  state = null
  $('key').value = $('search').value = ''
  $('login').hidden = false
  for (const id of ['metrics', 'rows', 'folder']) $(id).replaceChildren()
  $('sharing').hidden = $('library').hidden = $('metrics').hidden = $('logout').hidden = true
  $('address').textContent = ''
  document.body.classList.remove('connected')
}
async function get(path) {
  const response = await fetch(path, {headers: {Authorization: 'Bearer ' + key}, redirect: 'error'})
  if (!response.ok) {
    if (response.status === 401) throw new Error('Check your access key and try again.')
    throw new Error('Could not load the library.')
  }
  return response
}
function shareOrigin() {
  if (state.publicURL) return state.publicURL
  return !state.publicStatus || state.publicStatus === 'local' ? location.origin : null
}
async function copyServer() {
  const url = shareOrigin()
  if (!url) return
  try { await navigator.clipboard.writeText(url); message('Server address copied. Send the access key separately.') }
  catch { prompt('Copy server address', url) }
}
$('copyServer').onclick = copyServer
function render() {
  const connecting = !shareOrigin()
  $('sharing').hidden = !state.publicURL && !connecting
  $('scope').textContent = connecting ? 'Internet access pending' : 'Public HTTPS address'
  $('address').textContent = state.publicURL || (state.publicStatus === 'retrying'
    ? 'Tunnel unavailable. Retrying automatically. Local work can continue.'
    : 'Connecting to the internet…')
  $('copyServer').hidden = connecting
  const {projects, folders} = state
  const sel = $('folder'), chosen = sel.value
  const names = new Map(folders.map(f => [f.id, f.title]))
  sel.replaceChildren(new Option('All projects', ''), ...folders.map(f => new Option(f.title, f.id)))
  if (names.has(chosen)) sel.value = chosen
  const editors = new Set(projects.flatMap(p => p.editors.map(e => e.username)))
  $('metrics').replaceChildren(...[ ['Projects', folders.length], ['Documents', projects.length], ['Live editors', editors.size] ].map(([label, count]) => {
    const item = element('div', count === 1 ? label.slice(0, -1) : label)
    item.prepend(element('strong', count))
    return item
  }))
  const rows = $('rows')
  rows.replaceChildren()
  for (const project of projects) {
    const {title, id, folderID, workspace, modified, editors} = project
    if (sel.value && sel.value !== folderID) continue
    if (!title.toLowerCase().includes($('search').value.trim().toLowerCase())) continue
    if (location.hash && location.hash !== '#' + id) continue
    const row = element('article', '', 'row'), name = element('div', '', 'name')
    const tile = element('span', {Design:'◩', Vector:'✦', Slides:'▣'}[workspace], 'tile ' + workspace)
    name.append(element('b', title), element('small', [names.get(folderID), workspace, new Date(modified).toLocaleString()].filter(Boolean).join(' · ')))
    row.append(tile, name)
    if (editors.length) row.append(element('span', editors.map(e => e.name).join(', ') + ' · Live', 'chip'))
    const share = element('button', 'Copy link'), download = element('button', 'Download')
    share.disabled = connecting
    share.onclick = async () => {
      const link = shareOrigin() + '/#' + id
      try { await navigator.clipboard.writeText(link); message('Link copied. Team access required.') }
      catch { prompt('Copy document link', link) }
    }
    download.onclick = async () => {
      try {
        const blob = await (await get('/v1/projects/' + id)).blob()
        const a = document.createElement('a')
        a.href = URL.createObjectURL(blob)
        a.download = title.replace(/[/\\:]/g, '-') + '.' + ({Slides:'crslide', Vector:'crvector'}[workspace] || 'creativeroom')
        a.click()
        setTimeout(() => URL.revokeObjectURL(a.href), 30000)
      } catch (e) { message(e.message) }
    }
    const open = element('button', 'Open in CreativeRoom')
    open.onclick = () => { location.href = 'creativeroom://project/' + state.serverID + '/' + id }
    row.append(open, share, download)
    rows.append(row)
  }
  if (!rows.childElementCount) {
    const empty = element('div', '', 'empty')
    if (projects.length || location.hash) empty.textContent = 'No matching documents.'
    else {
      empty.append(element('h2', 'Your library is ready'),
        element('p', 'In CreativeRoom, go to Settings → Server, enter this address and your access key, then create a design.'))
      if ($('sharing').hidden) {
        const copy = element('button', 'Copy server address')
        copy.onclick = copyServer
        empty.append(copy)
      }
    }
    rows.append(empty)
  }
  if (location.hash) {
    const all = element('button', 'Show all documents')
    all.onclick = () => { location.hash = '' }
    rows.append(all)
  }
}
async function refresh() {
  if (!key || busy) return
  busy = true
  const current = key
  try {
    const data = await (await get('/v1/dashboard')).json()
    if (key !== current) return
    const changed = JSON.stringify(data) !== JSON.stringify(state)
    state = data
    online(true)
    $('login').hidden = true
    $('library').hidden = $('metrics').hidden = $('logout').hidden = false
    document.body.classList.add('connected')
    if (changed) render()
  } catch (error) {
    if (current !== key) return
    if (error instanceof TypeError) online(false)
    if (state && error instanceof TypeError) message('Offline. Showing the last update.')
    else { logout(); $('error').textContent = error.message }
  } finally { busy = false }
}
$('login').onsubmit = event => {
  event.preventDefault()
  key = $('key').value.trim()
  $('key').value = $('error').textContent = ''
  refresh()
}
$('logout').onclick = logout
$('refresh').onclick = refresh
$('search').oninput = $('folder').onchange = render
window.onhashchange = () => { if (state) render() }
window.onpagehide = logout
function check() {
  if (document.hidden) return
  if (state) refresh()
  else fetch('/health').then(r => online(r.ok)).catch(() => online(false))
}
check()
setInterval(check, 6000)
