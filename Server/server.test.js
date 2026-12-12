import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { mkdtempSync, rmSync, readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { randomUUID } from 'node:crypto'
import WebSocket from 'ws'
import { apply } from './design.js'

const field = _0 => ({field: {_0}})
const item = _0 => ({item: {_0}})
const sample = () => JSON.parse(readFileSync(new URL('../Examples/Phase Study.creativeroom', import.meta.url)))

test('concurrent inserts, ordering and comment threads use stable IDs', () => {
  const tree = sample(), board = tree.boards[0]
  const path = [field('boards'), item(board.id)]
  const [a, b] = board.layers
  const c = {...a, id: randomUUID()}
  const layers = [...path, field('layers')]
  apply(tree, {changes: [
    {path: [...layers, item(c.id)], value: c},
    {path: layers, order: [b.id, a.id]},
    {path: [...path, field('comments')], value: [{id: randomUUID(), messages: [{id: randomUUID()}]}]},
    {path: [...path, field('comments')], value: [{id: randomUUID(), messages: [{id: randomUUID()}]}]}
  ]})
  assert.equal(board.layers[0].id, b.id)
  assert.equal(board.layers.at(-1).id, c.id)
  assert.equal(board.comments.length, 2)
  assert.throws(() => apply(tree, {changes: [{path: [field('__proto__')], value: {}}]}))
})

test('authorized library, durable edits, room isolation and concurrent lifecycle', {timeout: 15000}, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'cr-test-'))
  const token = randomUUID(), teammate = randomUUID()
  const headers = {Authorization: 'Bearer ' + token}
  let processHandle, base
  const clients = []
  t.after(async () => {
    for (const client of clients) client.terminate()
    if (processHandle?.exitCode === null && !processHandle.signalCode) {
      processHandle.kill()
      await once(processHandle, 'exit')
    }
    rmSync(dir, {recursive: true, force: true})
  })
  async function start() {
    processHandle = spawn(process.execPath, ['server.js'], {
      cwd: import.meta.dirname, env: {PORT: '0', CR_DATA: dir, CR_TOKENS: token + ',' + teammate},
      stdio: ['ignore', 'pipe', 'inherit']
    })
    const [line] = await once(processHandle.stdout, 'data')
    base = 'http://127.0.0.1:' + Number(String(line).trim().split(' ').at(-1)) + '/v1/projects'
  }
  function request(path = '', method = 'GET', json) {
    return fetch(base + path, {method, headers, body: JSON.stringify(json)})
  }
  async function connect(id) {
    const ws = new WebSocket(base.replace('http:', 'ws:') + '/' + id + '/live', {headers})
    clients.push(ws)
    await once(ws, 'open')
    ws.send(JSON.stringify({hello: {_0: {name: 'Editor', username: 'editor'}}}))
    const welcome = await receive(ws)
    return {ws, welcome: welcome.welcome}
  }
  async function receive(ws) {
    const [bytes] = await once(ws, 'message')
    return JSON.parse(bytes)
  }
  await start()
  const root = new URL('/', base)
  const page = await fetch(root)
  assert.match(page.headers.get('Content-Type'), /text\/html/)
  assert.match(await page.text(), /CreativeRoom Server/)
  const dashboard = new URL('/v1/dashboard', base)
  assert.equal((await fetch(dashboard)).status, 401)
  const read = async () => (await fetch(new URL('/v1/dashboard', base), {headers:{Authorization: 'Bearer ' + teammate}})).json()
  const {serverID} = await read()
  assert.equal((await fetch(dashboard, {headers:{...headers, 'X-Library-ID': randomUUID()}})).status, 409)
  const folder = {id: randomUUID(), title: 'Team'}
  for (let i = 0; i < 2; i++) {
    await fetch(new URL('/v1/folders', base), {method:'POST', headers, body:JSON.stringify(folder)})
  }
  assert.deepEqual((await read()).folders, [folder])
  assert.equal((await fetch(base)).status, 401)
  assert.equal((await fetch(base, {headers:{...headers, Origin:'https://example.org'}})).status, 401)
  const design = sample()
  const create = async title => (await request('', 'POST', {title, design})).json()
  const id = randomUUID()
  const upload = {id, title:'Shared', folderID:folder.id, design}
  const project = await (await request('', 'POST', upload)).json()
  assert.equal(project.folderID, folder.id)
  assert.equal((await request('', 'POST', upload)).status, 409)
  const other = await create('Other')
  const path = '/' + project.id
  assert.equal((await (await request()).json()).length, 2)
  const refused = new WebSocket(base.replace('http:', 'ws:') + path + '/live')
  await once(refused, 'error')
  const a = await connect(project.id)
  const prior = receive(a.ws)
  const b = await connect(project.id)
  assert.equal((await prior).roster._0.length, 2)
  assert.equal(b.welcome._3.length, 2)
  assert.equal((await read()).projects.find(p => p.id === id).editors.length, 2)
  assert.equal((await request(path, 'PUT', {revision:0, design})).status, 409)
  assert.equal((await request(path, 'DELETE', project)).status, 409)
  const cursor = receive(b.ws)
  a.ws.send(JSON.stringify({cursor: {_0:'spoof', _1:{page:design.boards[0].id}}}))
  assert.equal((await cursor).cursor._0, a.welcome._0)
  const edit = (key, value) => JSON.stringify({edit: {_0:randomUUID(), _1: {changes:[
    {path:[field('boards'),item(design.boards[0].id),field(key)], value}
  ]}}})
  for (let i = 1; i <= 65; i++) {
    const both = Promise.all([receive(a.ws), receive(b.ws)])
    a.ws.send(edit('name', 'Edit ' + i))
    const [ack, commit] = await both
    assert.deepEqual(ack, commit)
    assert.equal(ack.commit._0, a.welcome._0)
  }
  const lost = once(a.ws, 'close')
  a.ws.send(edit('width', -5))
  await lost
  assert.equal((await (await request(path)).json()).boards[0].width, design.boards[0].width)
  processHandle.kill('SIGKILL')
  await once(processHandle, 'exit')
  await start()
  assert.equal((await (await request('/'+other.id)).json()).boards[0].name, design.boards[0].name)
  assert.equal((await (await request(path)).json()).boards[0].name, 'Edit 65')
  assert.equal((await request(path, 'DELETE', project)).status, 409)
  assert.equal((await read()).serverID, serverID)
  assert.equal((await request(path, 'PUT', {revision:0, design})).status, 409)
  assert.equal((await request('/'+other.id, 'PUT', {revision:0, design})).status, 200)
  const renamed = await (await request(path, 'PATCH', {title:'Renamed', revision:65})).json()
  assert.equal(renamed.title, 'Renamed')
  assert.equal((await request(path, 'DELETE', renamed)).status, 200)
  assert.equal((await request(path)).status, 404)
})

test('public sharing stays off unless enabled, and a configured HTTPS domain wins', async () => {
  const {publicAccess} = await import('./public-access.js')
  assert.deepEqual(publicAccess({}).info(), {publicStatus:'local', publicURL:null})
  const fixed = publicAccess({CR_PUBLIC_URL:'https://studio.example.test/', CR_TUNNEL:'ngrok'})
  assert.deepEqual(fixed.info(), {publicStatus:'configured', publicURL:'https://studio.example.test'})
  for (const bad of ['https://name:secret@example.com', 'https://localhost', 'http://example.com',
                     'https://example.com/key', 'https://example.com/?key=value']) {
    assert.throws(() => publicAccess({CR_PUBLIC_URL:bad}))
  }
})

test('a tunnel must reach this instance and must close with the server', async t => {
  const {publicAccess} = await import('./public-access.js')
  const {writeFileSync, existsSync} = await import('node:fs')
  const dir = mkdtempSync(join(tmpdir(), 'cr-agent-'))
  const bin = join(dir, 'agent'), closed = join(dir, 'closed')
  writeFileSync(bin, `#!${process.execPath}
    if (process.env.CR_TOKENS || !process.argv.includes('--inspect=false') ||
        !process.argv.includes('http://127.0.0.1:4321')) process.exit(1)
    process.on('SIGTERM', () => {
      require('node:fs').writeFileSync(${JSON.stringify(closed)}, 'ok')
      process.exit(0)
    })
    console.log(JSON.stringify({msg:'started tunnel', url:'https://studio.example.test'}))
    setInterval(() => {}, 1000)
  `, {mode:0o700})
  const tunnel = publicAccess({CR_TUNNEL:'ngrok', CR_NGROK_BIN:bin, CR_TOKENS:'private'})
  t.after(() => { tunnel.stop(); rmSync(dir, {recursive:true, force:true}) })
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    assert.equal(url, 'https://studio.example.test/health')
    assert.equal(options.redirect, 'error')
    assert.equal(options.headers, undefined)
    return new Response('ok', {headers:{'X-CreativeRoom-Instance':tunnel.instance}})
  })
  tunnel.start({address:'127.0.0.1', port:4321})
  assert.equal(tunnel.info().publicURL, null)
  for (let i=0; i<150 && !tunnel.info().publicURL; i++) await new Promise(r => setTimeout(r, 20))
  assert.deepEqual(tunnel.info(), {publicStatus:'online', publicURL:'https://studio.example.test'})
  tunnel.stop()
  for (let i=0; i<150 && !existsSync(closed); i++) await new Promise(r => setTimeout(r, 20))
  assert.ok(existsSync(closed))
  assert.equal(tunnel.info().publicURL, null)
})
