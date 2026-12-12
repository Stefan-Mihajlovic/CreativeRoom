import { publicAccess } from './public-access.js'
import { createServer } from 'node:http'
import { mkdirSync, readFileSync } from 'node:fs'
import { randomUUID, timingSafeEqual } from 'node:crypto'
import { DatabaseSync } from 'node:sqlite'
import { WebSocketServer, WebSocket } from 'ws'
import { apply, validate, limit, requireValid, uuid } from './design.js'

const tokens = (process.env.CR_TOKENS ?? '').split(',').map(s => s.trim())
if (tokens.some(t => !/^[A-Za-z0-9_-]{32,256}$/.test(t))) {
  throw new Error('Set CR_TOKENS to one or more comma-separated keys. Generate each with openssl rand -hex 32.')
}
const keys = tokens.map(t => Buffer.from('Bearer ' + t))
function authorized(req) {
  const supplied = Buffer.from(req.headers.authorization ?? '')
  return !req.headers.origin && keys.some(k => k.length === supplied.length && timingSafeEqual(k, supplied))
}

const access = publicAccess()
const dir = process.env.CR_DATA || './data'
mkdirSync(dir, { recursive: true, mode: 0o700 })
const db = new DatabaseSync(dir + '/library.sqlite')
db.exec(`PRAGMA journal_mode=WAL;
  PRAGMA synchronous=FULL;
  PRAGMA foreign_keys=ON;
  CREATE TABLE IF NOT EXISTS projects (
    id TEXT PRIMARY KEY, title TEXT NOT NULL, workspace TEXT NOT NULL,
    modified INTEGER NOT NULL, revision INTEGER NOT NULL, snapshot TEXT NOT NULL
  );
  CREATE TABLE IF NOT EXISTS edits (
    project TEXT REFERENCES projects(id) ON DELETE CASCADE,
    revision INTEGER NOT NULL, patch TEXT NOT NULL, PRIMARY KEY(project, revision)
  );`)
db.exec(`CREATE TABLE IF NOT EXISTS folders (id TEXT PRIMARY KEY, title TEXT NOT NULL);
  CREATE TABLE IF NOT EXISTS library (id TEXT PRIMARY KEY);`)
if (!db.prepare('PRAGMA table_info(projects)').all().some(c => c.name === 'folderID')) {
  db.exec('ALTER TABLE projects ADD COLUMN folderID TEXT REFERENCES folders(id)')
}
const serverID = db.prepare('SELECT id FROM library').get()?.id ?? randomUUID()
db.prepare('INSERT OR IGNORE INTO library VALUES (?)').run(serverID)
const columns = 'id, title, workspace, modified, revision, folderID'
const list = db.prepare('SELECT ' + columns + ' FROM projects ORDER BY modified DESC')
const get = db.prepare('SELECT ' + columns + ' FROM projects WHERE id=?')
const snapshot = db.prepare('SELECT snapshot FROM projects WHERE id=?')
const changes = db.prepare('SELECT patch FROM edits WHERE project=? ORDER BY revision')
const rooms = new Map()

// Keep media out of routine writes. A checkpoint and its log belong to one transaction.
function load(id) {
  const tree = JSON.parse(snapshot.get(id).snapshot)
  for (const row of changes.iterate(id)) apply(tree, JSON.parse(row.patch))
  return tree
}
function commit(room, patch) {
  const { id } = room
  const revision = get.get(id).revision + 1
  try {
    const bytes = JSON.stringify(patch)
    // Inserted subtrees can be modified again within this batch. Keep the original
    // transaction intact for the journal and the other connected editors.
    apply(room.tree, JSON.parse(bytes))
    room.upperBound += Buffer.byteLength(bytes)
    let full
    if (revision % 64 === 0 || room.upperBound > limit) {
      full = JSON.stringify(room.tree)
      room.upperBound = Buffer.byteLength(full)
      requireValid(room.upperBound <= limit)
    }
    db.exec('BEGIN IMMEDIATE')
    db.prepare('UPDATE projects SET modified=?, revision=?, workspace=? WHERE id=?')
      .run(Date.now(), revision, room.tree.workspace ?? 'Design', id)
    if (full) {
      db.prepare('UPDATE projects SET snapshot=? WHERE id=?').run(full, id)
      db.prepare('DELETE FROM edits WHERE project=?').run(id)
    } else db.prepare('INSERT INTO edits VALUES (?,?,?)').run(id, revision, bytes)
    db.exec('COMMIT')
  } catch (error) {
    if (db.isTransaction) db.exec('ROLLBACK')
    room.tree = load(id)
    throw error
  }
}

async function body(req) {
  const chunks = []
  let count = 0
  for await (const chunk of req) {
    count += chunk.length
    if (count > limit + 1024) throw new RangeError()
    chunks.push(chunk)
  }
  return JSON.parse(Buffer.concat(chunks))
}
function label(value, length) {
  requireValid(typeof value === 'string' && value.trim() && value.length <= length && !/[\u0000-\u001f\u007f]/.test(value))
  return value.trim()
}
const assets = new Map([
  ['/', 'index.html', 'text/html'], ['/app.js', 'app.js', 'text/javascript'],
  ['/style.css', 'style.css', 'text/css'], ['/icon.png', 'icon.png', 'image/png']
].map(([path, name, mime]) => [path, {mime, data: readFileSync(new URL('./dashboard/' + name, import.meta.url))}]))

const http = createServer(async (req, res) => {
  const reply = (status, value) => {
    res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' })
    res.end(JSON.stringify(value))
  }
  try {
    res.setHeader('X-Content-Type-Options', 'nosniff')
    res.setHeader('Referrer-Policy', 'no-referrer')
    res.setHeader('Content-Security-Policy', "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; object-src 'none'")
    const asset = assets.get(req.url)
    if (req.method === 'GET' && asset) {
      res.writeHead(200, {'Content-Type': asset.mime, 'Cache-Control': 'no-store'})
      return res.end(asset.data)
    }
    if (req.url === '/health' && req.method === 'GET') {
      res.setHeader('X-CreativeRoom-Instance', access.instance)
      return reply(200, { ok: true })
    }
    if (!authorized(req)) return reply(401, {})
    if (req.headers['x-library-id'] && req.headers['x-library-id'] !== serverID) return reply(409, {})
    if (req.url === '/v1/dashboard' && req.method === 'GET') {
      const folders = db.prepare('SELECT id, title FROM folders ORDER BY title').all()
      const projects = list.all().map(project => ({
        ...project, editors: Array.from(rooms.get(project.id)?.clients.values() ?? [], member => member.profile)
      }))
      return reply(200, {serverID, folders, projects, ...access.info()})
    }
    if (req.url === '/v1/folders' && req.method === 'POST') {
      const {id, title} = await body(req)
      requireValid(typeof id === 'string' && uuid.test(id))
      db.prepare('INSERT OR IGNORE INTO folders VALUES (?,?)').run(id, label(title, 100))
      return reply(201, db.prepare('SELECT * FROM folders WHERE id=?').get(id))
    }
    if (req.url === '/v1/projects') {
      if (req.method === 'GET') return reply(200, list.all())
      if (req.method === 'POST') {
        const {title, design, id = randomUUID(), folderID = null} = await body(req)
        requireValid(typeof id === 'string' && uuid.test(id) &&
          (folderID === null || (typeof folderID === 'string' && uuid.test(folderID) && db.prepare('SELECT id FROM folders WHERE id=?').get(folderID))))
        if (get.get(id)) return reply(409, {})
        validate(design)
        const bytes = JSON.stringify(design)
        if (Buffer.byteLength(bytes) > limit) return reply(413, {})
        db.prepare('INSERT INTO projects VALUES (?,?,?,?,0,?,?)')
          .run(id, label(title, 100), design.workspace ?? 'Design', Date.now(), bytes, folderID)
        return reply(201, get.get(id))
      }
    }
    const id = req.url.match(/^\/v1\/projects\/([a-f0-9-]+)$/)?.[1]
    if (id && get.get(id)) {
      if (req.method === 'GET') return reply(200, load(id))
      // A closed or offline document can only replace its exact base revision.
      if (req.method === 'PUT') {
        const {design, revision} = await body(req)
        validate(design)
        if (rooms.has(id) || get.get(id)?.revision !== revision) return reply(409, {})
        const bytes = JSON.stringify(design)
        if (Buffer.byteLength(bytes) > limit) return reply(413, {})
        try {
          db.exec('BEGIN IMMEDIATE')
          db.prepare('UPDATE projects SET snapshot=?, workspace=?, modified=?, revision=revision+1 WHERE id=?')
            .run(bytes, design.workspace ?? 'Design', Date.now(), id)
          db.prepare('DELETE FROM edits WHERE project=?').run(id)
          db.exec('COMMIT')
        } catch (error) {
          if (db.isTransaction) db.exec('ROLLBACK')
          throw error
        }
        return reply(200, get.get(id))
      }
      if (req.method === 'PATCH' || req.method === 'DELETE') {
        const {title, revision} = await body(req)
        if (rooms.has(id) || get.get(id)?.revision !== revision) return reply(409, {})
        if (req.method === 'DELETE') {
          db.prepare('DELETE FROM projects WHERE id=?').run(id)
          return reply(200, {})
        }
        db.prepare('UPDATE projects SET title=?, modified=?, revision=revision+1 WHERE id=?')
          .run(label(title, 100), Date.now(), id)
        return reply(200, get.get(id))
      }
    }
    reply(404, {})
  } catch (error) {
    if (error.code?.startsWith('ERR_SQLITE')) return reply(500, {})
    reply(error instanceof RangeError ? 413 : 400, {})
  }
})

const sockets = new WebSocketServer({ noServer: true, maxPayload: limit })
function send(client, data) {
  if (client.readyState !== WebSocket.OPEN) return
  if (client.bufferedAmount > limit + 8 * 1024 * 1024) return client.terminate()
  client.send(data)
}
function profile(value) {
  // Only relay display names. The server never needs the local account photo.
  return { name: label(value.name, 64), username: label(value.username, 40) }
}
function join(ws, id) {
  let room = rooms.get(id)
  if (!room) {
    const tree = load(id)
    room = {id, tree, upperBound: Buffer.byteLength(JSON.stringify(tree)), clients: new Map(), connections: 0, color: 0}
    rooms.set(id, room)
  }
  room.connections++
  const {clients} = room
  const roster = () => [...clients.values()]
  function broadcast(packet, except) {
    const bytes = JSON.stringify(packet)
    for (const other of clients.keys()) if (other !== except) send(other, bytes)
  }
  const timer = setTimeout(() => ws.terminate(), 10000)
  ws.alive = true
  ws.on('pong', () => { ws.alive = true })
  ws.on('error', () => ws.terminate())
  ws.on('close', () => {
    clearTimeout(timer)
    if (clients.delete(ws)) broadcast({roster: {_0: roster()}})
    if (--room.connections === 0) rooms.delete(id)
  })
  ws.on('message', raw => {
    if (ws.readyState !== WebSocket.OPEN) return
    try {
      const packet = JSON.parse(raw)
      const member = clients.get(ws)
      if (!member) {
        requireValid(clients.size < 64 && rooms.get(id) === room && raw.length < 128 * 1024)
        const me = {id: randomUUID(), colorIndex: room.color++, profile: profile(packet.hello._0), access: 'edit'}
        clients.set(ws, me)
        clearTimeout(timer)
        send(ws, JSON.stringify({welcome: {_0: me.id, _1: get.get(id).title, _2: room.tree, _3: roster(), revision: get.get(id).revision}}))
        broadcast({roster: {_0: roster()}}, ws)
      } else if (packet.edit) {
        const {_0: tag, _1: patch} = packet.edit
        requireValid(uuid.test(tag))
        commit(room, patch)
        // Only acknowledge a change once SQLite has committed it.
        broadcast({commit: {_0: member.id, _1: tag, _2: patch}})
      } else if (packet.cursor) {
        if (raw.length <= 1024 * 1024) broadcast({cursor: {_0: member.id, _1: packet.cursor._1}}, ws)
      } else if (packet.profile) {
        member.profile = profile(packet.profile._0)
        broadcast({roster: {_0: roster()}})
      } else ws.close(1008)
    } catch {
      // An invalid batch must leave the sender with their local copy for recovery.
      ws.close(1008, 'Cannot accept this update')
    }
  })
}
http.on('upgrade', (req, socket, head) => {
  const id = req.url.match(/^\/v1\/projects\/([a-f0-9-]+)\/live$/)?.[1]
  if (!authorized(req) || (req.headers['x-library-id'] && req.headers['x-library-id'] !== serverID) || !id || !get.get(id)) return socket.destroy()
  sockets.handleUpgrade(req, socket, head, ws => {
    try { join(ws, id) } catch { ws.close(1011) }
  })
})
setInterval(() => {
  for (const ws of sockets.clients) {
    if (!ws.alive) ws.terminate()
    else { ws.alive = false; ws.ping() }
  }
}, 25000).unref()
process.once('exit', access.stop)
for (const signal of ['SIGTERM', 'SIGINT']) process.once(signal, () => process.exit(0))
http.listen(Number(process.env.PORT ?? 8787), process.env.HOST ?? '127.0.0.1', () => {
  console.log('CreativeRoom listening on port ' + http.address().port)
  access.start(http.address())
})
