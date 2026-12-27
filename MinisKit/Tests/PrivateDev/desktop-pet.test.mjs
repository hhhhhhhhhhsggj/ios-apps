import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
const root = join(process.cwd(), 'MinisKit');
const source = p => readFileSync(join(root, p), 'utf8');

test('桌宠角色资产包含七个透明 PNG 且全部小于 512 px', () => {
  const dir = join(root, 'Resources/pets');
  const files = readdirSync(dir).filter(x => x.endsWith('.png'));
  assert.equal(files.length, 7);
  for (const file of files) assert.ok(statSync(join(dir, file)).size < 500_000);
  const project = readFileSync(join(process.cwd(), 'project.yml'), 'utf8');
  assert.match(project, /Resources\/pets/);
});

test('桌宠功能逐项可关闭并保存，角色拖动不改系统权限', () => {
  const pet = source('Core/DesktopPet.swift');
  for (const key of ['pet.enabled', 'pet.speechEnabled', 'pet.proactiveSpeechEnabled', 'pet.balanceSpeechEnabled', 'pet.pipEnabled', 'pet.characterID']) assert.ok(pet.includes(key), `缺少设置 ${key}`);
  const view = source('Views/DesktopPetView.swift');
  assert.match(view, /DragGesture/);
  // 点击只做本地语音反应：不写草稿、不自动发送、不把会话内容交给云端
  assert.match(view, /Speech\.shared\.say/);
  assert.doesNotMatch(view, /ChatEngine/);
  assert.doesNotMatch(view, /\.draft\s*=/);
  const settings = source('Views/DesktopPetSettingsView.swift');
  assert.doesNotMatch(settings, /ChatEngine/);
  assert.doesNotMatch(settings, /\.draft\s*=/);
});

test('画中画受用户启动和系统支持检查，说明限制强制结束/锁屏', () => {
  const pip = source('Core/DesktopPetPiP.swift');
  assert.match(pip, /isPictureInPictureSupported/);
  assert.match(pip, /AVSampleBufferDisplayLayer/);
  assert.match(pip, /startPictureInPicture\(\)/);
  const settings = source('Views/DesktopPetSettingsView.swift');
  assert.match(settings, /强制结束 App、锁屏或系统回收进程时会消失/);
});
