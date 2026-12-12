import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { randomUUID } from 'node:crypto'

function origin(value) {
  const url = new URL(value)
  if (url.protocol !== 'https:' || url.username || url.password || url.pathname !== '/' ||
      url.search || url.hash || ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)) {
    throw new Error('CR_PUBLIC_URL must be a public HTTPS origin without a path or credentials.')
  }
  return url.origin
}

// Only the operator can select a public address. Never trust incoming Host or
// forwarded headers, and never send library credentials to a discovery endpoint.
export function publicAccess(env = process.env) {
  const instance = randomUUID()
  const fixed = env.CR_PUBLIC_URL ? origin(env.CR_PUBLIC_URL) : null
  const tunnel = !fixed && env.CR_TUNNEL === 'ngrok'
  if (!fixed && env.CR_TUNNEL && !['off', 'ngrok'].includes(env.CR_TUNNEL)) {
    throw new Error('Use CR_TUNNEL=ngrok or CR_TUNNEL=off.')
  }
  let child, retry, check, startup, stopped = false, delay = 3000
  let status = fixed ? 'configured' : tunnel ? 'connecting' : 'local'
  let publicURL = fixed
  function update(next, url = null) {
    if (status === next && publicURL === url) return
    status = next
    publicURL = url
    if (url) console.log('CreativeRoom public address ' + url)
    else if (next === 'retrying') console.warn('Public link unavailable. Local access continues. Retrying…')
  }

  function start(address) {
    if (fixed) console.log('CreativeRoom public address ' + fixed)
    if (!tunnel || stopped || child) return
    const host = address.address === '0.0.0.0' ? '127.0.0.1' : address.address
    const upstream = 'http://' + (host.includes(':') ? '[' + host + ']' : host) + ':' + address.port
    const agent = spawn(env.CR_NGROK_BIN || 'ngrok', [
      'http', upstream, '--name=creativeroom', '--inspect=false', '--log=stdout', '--log-format=json'
    ], {
      stdio: ['ignore', 'pipe', 'ignore'],
      env: Object.fromEntries(['PATH', 'HOME', 'USER', 'SystemRoot', 'LOCALAPPDATA', 'NGROK_AUTHTOKEN']
        .filter(name => env[name]).map(name => [name, env[name]]))
    })
    child = agent
    startup = setTimeout(() => agent.kill(), 45000)
    let candidate
    async function verify(url) {
      let reachable = false
      try {
        const response = await fetch(url + '/health', {redirect: 'error', signal: AbortSignal.timeout(8000)})
        reachable = response.ok && response.headers.get('x-creativeroom-instance') === instance
        await response.body?.cancel()
      } catch { /* The edge can take a few seconds to become available. */ }
      if (stopped || child !== agent || candidate !== url) return
      if (reachable) {
        clearTimeout(startup)
        delay = 3000
        update('online', url)
      } else {
        update('retrying')
      }
      check = setTimeout(() => verify(url), reachable ? 300000 : 10000)
    }
    createInterface({input: agent.stdout}).on('line', line => {
      if (stopped || child !== agent) return
      let record
      try { record = JSON.parse(line) } catch { return }
      if (record.msg === 'started tunnel' && record.url?.startsWith('https://')) {
        try { candidate = origin(record.url) } catch { return }
        clearTimeout(check)
        verify(candidate)
      } else if (record.msg === 'session closed' || record.msg === 'session closing') {
        candidate = null
        clearTimeout(check)
        update('retrying')
      } else if (record.lvl === 'eror' || record.lvl === 'error') {
        const code = line.match(/ERR_NGROK_\d+/)?.[0]
        if (code) console.warn('CreativeRoom tunnel error ' + code)
      }
    })
    agent.on('error', () => console.warn('Cannot run ngrok. Check the agent path and installation.'))
    agent.once('close', () => {
      clearTimeout(startup)
      clearTimeout(check)
      child = null
      if (stopped) return
      update('retrying')
      retry = setTimeout(() => start(address), delay)
      delay = Math.min(60000, delay * 2)
    })
  }
  function stop() {
    stopped = true
    clearTimeout(retry)
    clearTimeout(check)
    clearTimeout(startup)
    child?.kill()
    update('local')
  }
  return {start, stop, instance, info: () => ({publicURL, publicStatus: status})}
}
