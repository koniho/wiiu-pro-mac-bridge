// Shares the controller with local web pages. Usage: node server.mjs [port]
import { spawn } from 'node:child_process'
import { existsSync, readFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { fileURLToPath } from 'node:url'

const port = Number(process.argv[2] ?? 5252)
const path = (name) => fileURLToPath(new URL(name, import.meta.url))
const local = /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/
const files = { '/': ['test.html', 'text/html'], '/wiiu.js': ['wiiu.js', 'text/javascript'] }
const pages = new Set()
let status = 'Starting', state = null

if (!existsSync(path('bridge'))) {
  console.error('Run ./build.sh first.')
  process.exit(1)
}

const server = createServer((req, res) => {
  const { origin, host } = req.headers
  // Only pages served from this computer may read the controller or run its motor.
  if (!local.test(`http://${host}`) || (origin && !local.test(origin))) return res.writeHead(403).end()
  if (origin) res.setHeader('access-control-allow-origin', origin)
  res.setHeader('cache-control', 'no-store')
  const url = req.url.split('?')[0]
  if (req.method === 'GET' && files[url]) {
    res.setHeader('content-type', files[url][1])
    return res.end(readFileSync(path(files[url][0])))
  }
  if (req.method === 'GET' && url === '/events') {
    res.writeHead(200, { 'content-type': 'text/event-stream' })
    res.write(`data: ${JSON.stringify({ status, state })}\n\n`)
    pages.add(res)
    return req.on('close', () => pages.delete(res))
  }
  if (req.method === 'POST' && url === '/rumble' && origin) {
    let body = ''
    req.on('data', (chunk) => { if (body.length < 64) body += chunk })
    return req.on('end', () => {
      const [ms, strength] = body.split(' ').map(Number)
      const valid = Number.isFinite(ms) && Number.isFinite(strength)
      if (valid) bridge.stdin.write(`r ${ms} ${strength}\n`)
      res.writeHead(valid ? 204 : 400).end()
    })
  }
  res.writeHead(404).end()
})

let bridge
server.on('error', (error) => {
  console.error(error.code === 'EADDRINUSE' ? `Port ${port} is in use. Try: node server.mjs ${port + 1}` : error)
  process.exit(1)
})
server.listen(port, '127.0.0.1', () => {
  console.log(`Test page: http://127.0.0.1:${port}/`)
  bridge = spawn(path('bridge'), { stdio: ['pipe', 'pipe', 'inherit'] })
  bridge.on('exit', (code, signal) => {
    console.error('The bridge stopped', code ?? signal)
    process.exit(1)
  })
  let tail = ''
  bridge.stdout.on('data', (chunk) => {
    const lines = (tail + chunk).split('\n')
    tail = lines.pop()
    for (const line of lines) read(line)
  })
})

function read(line) {
  if (line[0] === 'S') {
    status = line.slice(2)
    if (!/^(Write failed|First report)/.test(status)) state = null
    console.log(status)
  }
  if (line[0] === 'P') {
    const [buttons, ...axes] = line.slice(2).split(' ').map(Number)
    if (!state) console.log('Receiving controller input')
    state = { buttons, axes }
  }
  for (const page of pages) page.write(`data: ${JSON.stringify({ status, state })}\n\n`)
}
