// Match LiveEdits.swift. Paths use stable IDs even when a peer has reordered a list.
export const limit = 64 * 1024 * 1024
export const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i
export function requireValid(ok) {
  if (!ok) throw new Error('Invalid document or message')
}

function unique(items) {
  const ids = new Set()
  for (const {id} of items) {
    requireValid(uuid.test(id) && !ids.has(id.toLowerCase()))
    ids.add(id.toLowerCase())
  }
}

export function validate(design) {
  requireValid(Number.isInteger(design.version) && design.version > 0 && design.version <= 23 &&
    [undefined, 'Design', 'Slides', 'Vector'].includes(design.workspace) &&
    Array.isArray(design.boards) && design.boards.length)
  unique(design.boards)
  for (const page of design.boards) {
    requireValid(typeof page.name === 'string' && typeof page.background === 'string' &&
      [page.width, page.height].every(v => Number.isFinite(v) && v >= 1 && v <= 8192) &&
      Array.isArray(page.layers))
    unique(page.layers)
    if (page.comments !== undefined) {
      requireValid(Array.isArray(page.comments))
      unique(page.comments)
      for (const thread of page.comments) {
        requireValid(Array.isArray(thread.messages) && thread.messages.length > 0)
        unique(thread.messages)
      }
    }
    const frames = new Set(page.layers.filter(layer => layer.kind === 'frame').map(layer => layer.id))
    const parents = new Map()
    for (const layer of page.layers) {
      requireValid([layer.x, layer.y, layer.width, layer.height, layer.opacity].every(Number.isFinite) &&
        layer.width > 0 && layer.height > 0 && layer.opacity >= 0 && layer.opacity <= 1 &&
        typeof layer.kind === 'string' && typeof layer.name === 'string')
      if (layer.parentID) {
        requireValid(frames.has(layer.parentID))
        parents.set(layer.id, layer.parentID)
      }
    }
    for (const id of parents.keys()) {
      const seen = new Set()
      for (let key = id; parents.has(key); key = parents.get(key)) {
        requireValid(seen.size < 128 && !seen.has(key))
        seen.add(key)
      }
    }
  }
}

function change(root, {path, value, order}) {
  requireValid(Array.isArray(path) && path.length > 0 && path.length <= 48)
  let node = root
  for (const [i, part] of path.entries()) {
    const last = i === path.length - 1
    const field = part.field?._0
    const id = part.item?._0
    requireValid(Object.keys(part).length === 1)
    if (node == null) return // A concurrent deletion wins.
    if (typeof field === 'string') {
      requireValid(!['__proto__', 'constructor', 'prototype'].includes(field))
      if (typeof node !== 'object' || Array.isArray(node)) return
      if (last && !order) {
        if (field === 'comments' && i === 2 && Array.isArray(value) && Array.isArray(node.comments)) {
          const ids = new Set(node.comments.map(c => c.id))
          node.comments.push(...value.filter(c => !ids.has(c.id)))
        } else if (value == null) delete node[field]
        else node[field] = value
        return
      }
      node = Object.hasOwn(node, field) ? node[field] : undefined
    } else {
      requireValid(typeof id === 'string')
      if (!Array.isArray(node)) return
      const index = node.findIndex(item => item?.id === id)
      if (last && !order) {
        if (value != null) requireValid(value.id === id)
        if (index < 0) { if (value != null) node.push(value) }
        else if (value == null) node.splice(index, 1)
        else node[index] = value
        return
      }
      node = node[index]
    }
  }
  if (Array.isArray(node)) {
    requireValid(Array.isArray(order) && order.every(id => typeof id === 'string'))
    const positions = new Set(order)
    requireValid(positions.size === order.length)
    const byID = new Map(node.map(item => [item.id, item]))
    const sorted = order.map(id => byID.get(id)).filter(Boolean)
    let j = 0
    for (let i = 0; i < node.length; i++) {
      if (positions.has(node[i].id)) node[i] = sorted[j++] ?? node[i]
    }
  }
}

export function apply(design, patch) {
  requireValid(Array.isArray(patch.changes) && patch.changes.length <= 200000)
  for (const edit of patch.changes) change(design, edit)
  validate(design)
}
