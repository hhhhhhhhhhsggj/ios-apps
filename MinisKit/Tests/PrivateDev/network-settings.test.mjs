import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';

const kit = new URL('../../MinisKit/', import.meta.url);
const read = p => readFileSync(new URL(p, kit), 'utf8');
const core = {
  settings: read('Core/LumoNetworkSettings.swift'),
  policy: read('Core/LumoNetworkPolicy.swift'),
  discovery: read('Core/LumoNetworkDiscovery.swift'),
  tailscale: read('Core/LumoNetworkTailscale.swift'),
  dns: read('Core/LumoNetworkDNS.swift')
};
const views = {
  root: read('Views/LumoNetworkView.swift'),
  routing: read('Views/LumoNetworkRoutingView.swift'),
  proxy: read('Views/LumoNetworkProxyView.swift'),
  tailscale: read('Views/LumoNetworkTailscaleView.swift'),
  dns: read('Views/LumoNetworkDNSView.swift'),
  bonjour: read('Views/LumoNetworkBonjourView.swift')
};
const all = { ...core, ...views };
const joined = Object.values(all).join('\n');
const pageViews = [views.routing, views.proxy, views.tailscale, views.dns, views.bonjour];

function swiftFiles(dir, out = []) {
  for (const name of readdirSync(dir)) {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) swiftFiles(full, out);
    else if (name.endsWith('.swift')) out.push(full);
  }
  return out;
}

test('入口 API：LumoNetworkMode 五种模式与 LumoNetworkView(mode:)', () => {
  const m = views.root;
  assert.match(m, /enum LumoNetworkMode[^{]*\{[\s\S]*?case routing[\s\S]*?case proxy[\s\S]*?case tailscale[\s\S]*?case dns[\s\S]*?case bonjour/);
  assert.match(m, /@MainActor\s+struct LumoNetworkView: View \{/);
  assert.match(m, /let mode: LumoNetworkMode/);
  assert.match(m, /init\(mode: LumoNetworkMode\)/);
  assert.match(m, /case \.routing:\s*\n\s*LumoNetworkRoutingView\(\)/);
  assert.match(m, /case \.proxy:\s*\n\s*LumoNetworkProxyView\(\)/);
  assert.match(m, /case \.tailscale:\s*\n\s*LumoNetworkTailscaleView\(\)/);
  assert.match(m, /case \.dns:\s*\n\s*LumoNetworkDNSView\(\)/);
  assert.match(m, /case \.bonjour:\s*\n\s*LumoNetworkBonjourView\(\)/);
  assert.match(m, /\.navigationTitle\(mode\.navigationTitle\)/);
});

test('五个页面用原生 Form 分组、主文字 primary、说明文字灰色', () => {
  for (const page of pageViews) {
    assert.match(page, /Form \{/);
    assert.match(page, /\.formStyle\(\.grouped\)/);
    assert.doesNotMatch(page, /lumoCard|LumoAuraBackground|LinearGradient|\.background\(Material/);
  }
  const viewCorpus = Object.values(views).join('\n');
  assert.match(viewCorpus, /\.foregroundStyle\(\.primary\)/);
  assert.match(viewCorpus, /\.foregroundStyle\(\.secondary\)/);
  assert.match(views.root, /struct LumoNetworkHint: View[\s\S]*?\.foregroundStyle\(\.secondary\)/);
  assert.match(views.root, /struct LumoNetworkFeedback: View[\s\S]*?\.foregroundStyle\(\.primary\)/);
});

test('网络策略：非 actor、线程安全、系统/直连/自配代理三类 URLSessionConfiguration', () => {
  const p = core.policy;
  assert.match(p, /final class LumoNetworkPolicy: @unchecked Sendable/);
  assert.doesNotMatch(p, /@MainActor|^\s*actor\s/m);
  assert.doesNotMatch(p, /LumoNetworkSettingsModel/);
  assert.match(p, /private let lock = NSLock\(\)/);
  assert.match(p, /static func session\(scope: String\) -> URLSession/);
  assert.match(p, /func session\(scope: String\) -> URLSession/);
  assert.match(p, /URLSessionConfiguration\.default/);
  assert.match(p, /case \.direct:\s*\n\s*\/\/[^\n]*\n\s*configuration\.connectionProxyDictionary = \[:\]/);
  assert.ok(p.includes('ProxyConfiguration(httpCONNECTProxy:endpoint)'));
  assert.ok(p.includes('tlsOptions:NWProtocolTLS.Options()'));
  assert.ok(p.includes('ProxyConfiguration(socksv5Proxy:endpoint)'));
  assert.ok(p.includes('config.applyCredential(username:proxy.username,password:proxy.password)'));
  assert.ok(p.includes('config.allowFailover=false') && p.includes('configuration.proxyConfigurations=[config]'));
  assert.match(p, /guard settings\.routingEnabled else \{ return \.system \}/);
  assert.match(p, /entries\[key\] = Entry\(revision: snapshot\.revision, route: route, session: session\)/);
  assert.match(p, /stale\?\.finishTasksAndInvalidate\(\)/);
  for (const banned of ['SystemConfiguration', 'SCNetwork', 'CFPreferences', 'NetworkExtension', 'NEVPNManager', 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY']) {
    assert.ok(!p.includes(banned), `policy 不得使用 ${banned}`);
  }
  assert.doesNotMatch(p, /URLSession\.shared\s*\./);
  assert.doesNotMatch(p, /(?:=|return)\s*URLSession\.shared\b/);
});

test('scope 固定 models/mcp/web，设置线程安全且密码只进 Keychain', () => {
  const s = core.settings;
  assert.match(s, /enum LumoNetworkScope: String, CaseIterable, Identifiable, Codable \{\s*\n\s*case models\s*\n\s*case mcp\s*\n\s*case web/);
  assert.match(s, /final class LumoNetworkSettingsStore: @unchecked Sendable/);
  assert.match(s, /private let lock = NSLock\(\)/);
  assert.match(s, /Keychain\.get\(account\)/);
  assert.match(s, /Keychain\.set\(password, for: account\)/);
  assert.match(s, /Keychain\.delete\(account\)/);
  assert.doesNotMatch(s, /encode\(password/);
  assert.match(s, /enum LumoNetworkRoute: Equatable, Hashable, Codable \{\s*\n\s*case system\s*\n\s*case direct\s*\n\s*case proxy\(UUID\)/);
  assert.match(s, /func sanitized\(\) -> LumoNetworkSettings/);
  assert.match(s, /inet_pton\(AF_INET6, host, &addr\)/);
  assert.match(s, /value\.contains\(":\/\/"\)/);
  assert.doesNotMatch(s, /URLSession\(configuration/);
});

test('LumoDiscovery：只浏览已声明 _http._tcp、关闭即停、用户自选连接', () => {
  const d = core.discovery;
  assert.match(d, /@MainActor\s+final class LumoDiscovery: ObservableObject \{/);
  assert.match(d, /static let shared = LumoDiscovery\(\)/);
  assert.match(d, /@Published var enabled: Bool \{/);
  assert.match(d, /static let serviceType = "_http\._tcp"/);
  assert.match(d, /NWBrowser\.Descriptor\.bonjourWithTXTRecord\(type: Self\.serviceType, domain: Self\.browseDomain\)/);
  assert.match(d, /parameters\.includePeerToPeer = false/);
  assert.match(d, /browser\.start\(queue: queue\)/);
  assert.match(d, /func stop\(\) \{[\s\S]*?browser\?\.cancel\(\)[\s\S]*?closeConnection\(\)/);
  assert.match(d, /func connect\(to service: LumoDiscoveredService\)/);
  assert.match(d, /guard enabled else \{\s*\n\s*connection = \.failed/);
  assert.match(d, /NWConnection\(to: service\.endpoint, using: \.tcp\)/);
  assert.doesNotMatch(d, /_services\._dns-sd\._udp|_altserver|\.bonjour\(type:/);
  assert.match(views.bonjour, /\$discovery\.enabled/);
  assert.match(views.bonjour, /discovery\.connect\(to: service\)/);
  assert.match(views.bonjour, /discovery\.disconnect\(\)/);
});

test('本地发现页面：未选 / 无结果 / 取消断开 / 无法访问都有反馈', () => {
  const b = views.bonjour;
  assert.match(b, /尚未选择服务/);
  assert.match(b, /暂未发现/);
  assert.match(b, /未开启浏览/);
  assert.match(b, /无法浏览 Bonjour 服务/);
  assert.match(b, /无法连接到所选服务/);
  assert.match(b, /未连接任何服务/);
  assert.match(b, /已断开与/);
  assert.match(b, /case \.failed\(let message\)/);
  assert.match(b, /discovery\.restartBrowsing\(\)/);
});

test('Tailscale：系统 App 协作，不是内置 VPN，只读检测与 MagicDNS 解析', () => {
  const t = core.tailscale;
  assert.match(t, /getifaddrs\(&pointer\)/);
  assert.match(t, /getaddrinfo\(name, nil, &hints, &info\)/);
  assert.match(t, /first == 100 && \(64\.\.\.127\)\.contains\(second\)/);
  assert.match(t, /fd7a:115c:a1e0:/);
  assert.match(t, /没有内置 Tailscale 节点/);
  assert.match(t, /不创建 VPN 配置/);
  assert.match(t, /不使用任何商业代理或 VPN 服务/);
  assert.match(t, /inet_pton|allowed\.contains|normalizedHostname/);
  assert.match(t, /enum LumoNetworkTailscale/);
  assert.match(views.tailscale, /LumoNetworkTailscale\.probeInterfaces\(\)/);
  assert.match(views.tailscale, /LumoNetworkTailscale\.resolve\(raw\)/);
  assert.match(views.tailscale, /尚未检查/);
  assert.match(views.tailscale, /尚未解析/);
  assert.match(views.tailscale, /未填写名称/);
  for (const banned of ['NEVPNManager', 'NETunnelProviderManager', 'NetworkExtension', 'tsnet', 'tailscale up', 'authKey', 'ExitNode', 'headscale']) {
    assert.ok(!t.includes(banned), `tailscale 核心不得包含 ${banned}`);
  }
});

test('DNS：复用现有引擎公开接口，校验输入并拒绝不可信内容', () => {
  const d = core.dns;
  assert.match(d, /AlpineSession\.shared\.run\(command, interactive: false, timeout: 60\)/);
  assert.match(d, /GuestKitSession\.shared\.executeCommand\(command, timeout: 60\)/);
  assert.doesNotMatch(d, /Process\(|posix_spawn|FileManager|URL\(fileURLWithPath/);
  assert.match(d, /static let maxServers = 3/);
  assert.match(d, /inet_pton\(AF_INET6, value, &addr\)/);
  assert.match(d, /inet_pton\(AF_INET, value, &addr4\)/);
  assert.match(d, /inet_ntop\(AF_INET6, &addr, &buffer/);
  assert.match(d, /value\.contains\("%"\)/);
  assert.match(d, /value\.contains\("\/"\)/);
  assert.match(d, /\.portNotAllowed/);
  assert.match(d, /\.hostnameNotAllowed/);
  assert.match(d, /server\.allSatisfy\(\{ \$0\.isHexDigit \|\| \$0 == "\." \|\| \$0 == ":" \}\)/);
  assert.match(d, /<<'\\\(token\)'/);
  assert.match(d, /cat 2>&1 > \\\(path\)/);
  assert.match(d, /lumo\.network\.dns\.backup\.\\\(target\.rawValue\)/);
  assert.match(d, /static let path = "\/etc\/resolv\.conf"/);
  assert.doesNotMatch(d, /SystemConfiguration|resolv\.conf\.bak|\/private\/etc|\/etc\/hosts/);
});

test('DNS 页面：需完全权限 + 手动确认；取消、无备份、读取失败都有反馈', () => {
  const v = views.dns;
  assert.match(v, /ToolAccess\.level >= 2/);
  assert.match(v, /需要「完全权限」才能写入或撤销/);
  assert.match(v, /已拒绝写入：DNS 写入需要「完全权限」/);
  assert.match(v, /已拒绝撤销/);
  assert.match(v, /\.alert\("确认写入容器的 \/etc\/resolv\.conf？", isPresented: \$confirmingApply, presenting: pendingServers\)/);
  assert.match(v, /Button\("取消", role: \.cancel\) \{\s*\n\s*pendingServers = nil\s*\n\s*localFeedback = "已取消写入/);
  assert.match(v, /Button\("确认写入"\)/);
  assert.match(v, /Task \{ await service\.apply\(servers: servers, target: target\) \}/);
  assert.match(v, /\.disabled\(service\.isWorking \|\| validServers == nil\)/);
  assert.match(v, /输入被拒绝，不会写入/);
  assert.match(v, /\.alert\("确认撤销并恢复原内容？", isPresented: \$confirmingRevert\)/);
  assert.match(v, /Button\("取消", role: \.cancel\) \{\s*\n\s*localFeedback = "已取消撤销/);
  assert.match(v, /Button\("确认撤销", role: \.destructive\)/);
  assert.match(v, /Task \{ await service\.revert\(target: target\) \}/);
  assert.match(v, /暂无可撤销的备份/);
  assert.match(v, /尚未读取/);
  assert.match(v, /操作未完成/);
  assert.match(v, /service\.apply\(servers: servers, target: target\)/, 'apply 只能出现在确认按钮里');
  assert.equal((v.match(/service\.apply\(/g) || []).length, 1);
  assert.equal((v.match(/service\.revert\(/g) || []).length, 1);
});

test('不重复定义已有类型：所有新类型只在 LumoNetwork* 文件中各定义一次', () => {
  const names = [
    'LumoNetworkScope', 'LumoNetworkRoute', 'LumoProxyKind', 'LumoProxyConfig', 'LumoNetworkSettings',
    'LumoNetworkSnapshot', 'LumoNetworkSettingsStore', 'LumoNetworkSettingsModel', 'LumoNetworkPolicy',
    'LumoNetworkPolicyNotes', 'LumoDiscoveredService', 'LumoDiscoveryConnection', 'LumoDiscovery',
    'LumoNetworkTailscaleError', 'LumoNetworkTailscale', 'LumoNetworkTailscaleNotes', 'LumoOnceGate',
    'LumoNetworkDNSTarget', 'LumoDNSFileState', 'LumoDNSInputIssue', 'LumoDNSInput', 'LumoDNSConfScript',
    'LumoNetworkDNSService', 'LumoNetworkDNSNotes', 'LumoNetworkMode', 'LumoNetworkView', 'LumoNetworkHint',
    'LumoNetworkFeedback', 'LumoNetworkValueRow', 'LumoNetworkRoutingView', 'LumoNetworkProxyView',
    'LumoProxyDraft', 'LumoNetworkProxyEditor', 'LumoNetworkTailscaleView', 'LumoNetworkDNSView',
    'LumoNetworkBonjourView'
  ];
  const files = [
    ...swiftFiles(new URL('Core/', kit).pathname),
    ...swiftFiles(new URL('Views/', kit).pathname)
  ].map(path => readFileSync(path, 'utf8'));
  const corpus = files.join('\n');
  for (const name of names) {
    const hits = corpus.match(new RegExp(`\\b(?:struct|class|enum|actor)\\s+${name}\\b`, 'g')) || [];
    assert.equal(hits.length, 1, `${name} 应只定义一次，实际 ${hits.length} 次`);
  }
  for (const shared of ['Keychain', 'LumoTheme', 'ToolAccess', 'AlpineSession', 'GuestKitSession', 'LumoIconTile']) {
    const ours = new RegExp(`\\b(?:struct|class|enum|actor)\\s+${shared}\\b`);
    for (const [key, text] of Object.entries(all)) {
      assert.ok(!ours.test(text), `${key} 不得重新定义已有类型 ${shared}`);
    }
  }
});

test('所有新文件不触碰系统网络设置、不联网、不发系统命令', () => {
  assert.doesNotMatch(joined, /URLSession\.shared\s*\./);
  assert.doesNotMatch(joined, /(?:=|return)\s*URLSession\.shared\b/);
  for (const banned of ['SystemConfiguration', 'SCNetwork', 'CFPreferences', 'NEVPNManager', 'NetworkExtension', 'NetworkInterface', 'Process(', 'posix_spawn', 'NSNetServiceBrowser']) {
    assert.ok(!joined.includes(banned), `LumoNetwork* 不得包含 ${banned}`);
  }
});
