import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'

import {
  createBrowserToolDefinitions,
  isAllowedBrowserUrl,
  resolveAgentBrowserConfig,
} from '../../app/assets/engine/web_search/browser_tools.mjs'

test('isAllowedBrowserUrl allows public http/https and blocks local/private hosts', () => {
  assert.equal(isAllowedBrowserUrl('https://example.com/'), true)
  assert.equal(isAllowedBrowserUrl('http://example.com/a?b=1'), true)
  assert.equal(isAllowedBrowserUrl('http://127.0.0.1:8080/'), false)
  assert.equal(isAllowedBrowserUrl('http://localhost:3000/'), false)
  assert.equal(isAllowedBrowserUrl('http://192.168.1.1/admin'), false)
  assert.equal(isAllowedBrowserUrl('http://10.0.0.5/'), false)
  assert.equal(isAllowedBrowserUrl('http://172.16.0.2/'), false)
  assert.equal(isAllowedBrowserUrl('file:///etc/passwd'), false)
  assert.equal(isAllowedBrowserUrl('javascript:alert(1)'), false)
})

test('browser_open and browser_read call loopback bridge with bearer auth', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'workspace-pilot-browser-test-'))
  const cfgPath = path.join(tmpDir, 'agent-browser.json')
  fs.writeFileSync(cfgPath, JSON.stringify({ port: 43210, token: 'test-token-123' }))

  const calls = []
  const fakeFetch = async (url, init) => {
    calls.push({ url, init })
    return {
      ok: true,
      status: 200,
      async json() {
        return {
          url: 'https://example.com/',
          title: 'Example Domain',
          text: 'This domain is for use in illustrative examples.',
          links: [{ text: 'More information', url: 'https://www.iana.org/domains/example' }],
        }
      },
    }
  }

  const tools = createBrowserToolDefinitions({
    fetchImpl: fakeFetch,
    configResolver: () => resolveAgentBrowserConfig({ WORKSPACE_PILOT_AGENT_BROWSER_CONFIG: cfgPath }),
  })
  const openTool = tools.find((t) => t.name === 'browser_open')
  assert.ok(openTool)

  const denied = await openTool.execute({ url: 'http://127.0.0.1/secret' })
  assert.match(denied.text, /拒绝访问/)
  assert.equal(calls.length, 0)

  const output = await openTool.execute({ url: 'https://example.com/' })
  assert.equal(calls.length, 1)
  assert.equal(calls[0].url, 'http://127.0.0.1:43210/open')
  assert.equal(calls[0].init.headers.authorization, 'Bearer test-token-123')
  assert.match(output.text, /Example Domain/)
  assert.match(output.text, /More information/)

  fs.rmSync(tmpDir, { recursive: true, force: true })
})

test('browser_type and browser_request_user invoke /type and blocking /request_user', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'workspace-pilot-browser-handoff-'))
  const cfgPath = path.join(tmpDir, 'agent-browser.json')
  fs.writeFileSync(cfgPath, JSON.stringify({ port: 43211, token: 'tok-xyz' }))

  const calls = []
  const fakeFetch = async (url, init) => {
    calls.push({ url, body: JSON.parse(init.body) })
    return {
      ok: true,
      status: 200,
      async json() {
        return {
          url: 'https://portal.example.com/dashboard',
          title: 'Member Dashboard',
          text: 'Welcome back, authenticated user.',
          links: [],
        }
      },
    }
  }

  const tools = createBrowserToolDefinitions({
    fetchImpl: fakeFetch,
    configResolver: () => resolveAgentBrowserConfig({ WORKSPACE_PILOT_AGENT_BROWSER_CONFIG: cfgPath }),
  })

  const typeTool = tools.find((t) => t.name === 'browser_type')
  const handoffTool = tools.find((t) => t.name === 'browser_request_user')
  assert.ok(typeTool)
  assert.ok(handoffTool)

  const typed = await typeTool.execute({ label: 'Search', text: 'project', submit: true })
  assert.equal(calls[0].url, 'http://127.0.0.1:43211/type')
  assert.equal(calls[0].body.submit, true)
  assert.match(typed.text, /Member Dashboard/)

  const handedBack = await handoffTool.execute({ reason: '请登录账号后交回 AI' })
  assert.equal(calls[1].url, 'http://127.0.0.1:43211/request_user')
  assert.equal(calls[1].body.reason, '请登录账号后交回 AI')
  assert.match(handedBack.text, /用户已完成协助操作/)
  assert.match(handedBack.text, /Welcome back, authenticated user/)

  fs.rmSync(tmpDir, { recursive: true, force: true })
})

test('all 8 browser tools satisfy dsh-tools defineTool contract', () => {
  const tools = createBrowserToolDefinitions()
  assert.equal(tools.length, 8)
  for (const t of tools) {
    assert.equal(typeof t.name, 'string')
    assert.equal(typeof t.description, 'string')
    assert.equal(typeof t.isConcurrencySafe, 'function', `${t.name} isConcurrencySafe must be a function`)
    assert.notEqual(t.parameters?.type, 'object', `${t.name} parameters must be flat property map`)
    assert.equal(t.output?.schema?.type, 'object', `${t.name} output.schema must be object`)
    assert.equal(typeof t.output?.render, 'function', `${t.name} output.render must be function`)
  }
})
