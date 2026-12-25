import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
const root = new URL('../../MinisKit/', import.meta.url)
const read = p => readFileSync(new URL(p, root), 'utf8')
const api = read('Core/LocalModelAPI.swift')
test('LocalModelAPI binds only to loopback and never advertises remote access', () => {
  assert.match(api, /\.ipv4\(\.loopback\)/)
  assert.match(api, /http:\/\/127\.0\.0\.1/)
  assert.doesNotMatch(api, /\.anyInterface|0\.0\.0\.0|\.ipv6\(\.any\)/)
})
test('OpenAI-compatible local endpoints only expose model list and chat completions', () => {
  assert.match(api, /\/v1\/models/)
  assert.match(api, /\/v1\/chat\/completions/)
  assert.doesNotMatch(api, /URLSession|https:\/\/|spawn|ToolRunner/)
  assert.match(api, /guard !busy/)
})
test('local responses are marked and no tool calls are executed', () => {
  assert.match(api, /x_lumo_local/)
  assert.doesNotMatch(api, /tool_calls.*ToolRunner|executeTool|eval\(/)
})
test('only installed GGUF files are selected by the service UI', () => {
  const ui = read('Views/LocalModelAPISheet.swift')
  assert.match(ui, /\.installed/)
  assert.match(ui, /API Base URL/)
  assert.match(ui, /仅单请求生成/)
})
