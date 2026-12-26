import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
const root = join(process.cwd(), 'MinisKit');
const src = p => readFileSync(join(root, p), 'utf8');

test('本地模型 API 默认回环、局域网需显式 scope', () => {
  const api = src('Core/LocalModelAPI.swift');
  assert.match(api, /enum LocalModelScope/);
  assert.match(api, /scope: LocalModelScope = \.loopback/);
  assert.match(api, /let host: NWEndpoint\.Host = scope == \.lan \? \.ipv4\(\.any\) : \.ipv4\(\.loopback\)/);
  assert.match(api, /includePeerToPeer = false/);
  assert.match(api, /privateIPv4Addresses/);
});

test('局域网 API 使用随机 Bearer 令牌且停止失效', () => {
  const api = src('Core/LocalModelAPI.swift');
  assert.match(api, /SecRandomCopyBytes/);
  assert.match(api, /repeating: 0, count: 32/);
  assert.match(api, /authorization|Authorization/);
  assert.match(api, /Bearer/);
  assert.match(api, /token = ""/);
  assert.match(api, /WWW-Authenticate/);
  assert.doesNotMatch(api, /UserDefaults.*token|Keychain.*token/);
});

test('局域网模型 API 明确提示明文风险', () => {
  const ui = src('Views/LocalModelAPISheet.swift');
  const plist = src('Info.plist');
  assert.match(ui, /允许局域网访问/);
  assert.match(ui, /HTTP 明文/);
  assert.match(ui, /Bearer 令牌/);
  assert.match(plist, /局域网本地模型 API/);
});
