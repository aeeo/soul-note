#!/usr/bin/env node
/**
 * 组装 Windows x64 未签名便携版：
 *   build/windows-x64/{soul-note.exe, soul-note-cli.exe, soul-note-mcp.exe, README.txt, LICENSE}
 *   dist/SoulNote-<版本>-windows-x64.zip
 *   dist/SHA256SUMS-windows-x64
 *
 * 只用 Node 内置模块与系统 cargo；版本来源是 Sources/SoulNoteCore/Version.swift。
 *
 * 环境变量：
 *   EXPECTED_VERSION=tag（去掉 v 的版本号）；不一致时失败。
 */
import { spawnSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const EXPECTED_VERSION = process.env.EXPECTED_VERSION || '';

function fail(message) {
  console.error(`\n[package-windows] 失败：${message}`);
  process.exit(1);
}

function readVersion() {
  const swift = fs.readFileSync(path.join(ROOT, 'Sources/SoulNoteCore/Version.swift'), 'utf8');
  const match = swift.match(/static let value = "([^"]+)"/);
  if (!match) fail('未能从 Sources/SoulNoteCore/Version.swift 读出版本号');
  return match[1];
}

function run(command, args, options = {}) {
  console.log(`==> ${command} ${args.join(' ')}`);
  const result = spawnSync(command, args, {
    cwd: ROOT,
    stdio: 'inherit',
    shell: false,
    ...options,
  });
  if (result.error) fail(`启动 ${command} 失败：${result.error.message}`);
  if (result.status !== 0) fail(`${command} 退出码 ${result.status}`);
}

function sha256(buffer) {
  return crypto.createHash('sha256').update(buffer).digest('hex');
}

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let index = 0; index < 256; index += 1) {
    let value = index;
    for (let bit = 0; bit < 8; bit += 1) {
      value = value & 1 ? 0xedb88320 ^ (value >>> 1) : value >>> 1;
    }
    table[index] = value >>> 0;
  }
  return table;
})();

function crc32(buffer) {
  let crc = 0xffffffff;
  for (let index = 0; index < buffer.length; index += 1) {
    crc = CRC_TABLE[(crc ^ buffer[index]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function dosDateTime(date) {
  const year = Math.max(1980, date.getFullYear());
  const time = ((date.getHours() & 0x1f) << 11)
    | ((date.getMinutes() & 0x3f) << 5)
    | ((date.getSeconds() >> 1) & 0x1f);
  const day = (((year - 1980) & 0x7f) << 9)
    | (((date.getMonth() + 1) & 0x0f) << 5)
    | (date.getDate() & 0x1f);
  return { time, day };
}

// 最小 ZIP 写入器：deflate + CRC32；UTF-8 文件名；不依赖 npm 包或系统 tar。
function buildZip(entries) {
  const { time, day } = dosDateTime(new Date());
  const chunks = [];
  const central = [];
  let offset = 0;
  for (const entry of entries) {
    const name = Buffer.from(entry.name, 'utf8');
    const data = entry.data;
    const compressed = zlib.deflateRawSync(data, { level: 9 });
    const crc = crc32(data);

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6);
    local.writeUInt16LE(8, 8);
    local.writeUInt16LE(time, 10);
    local.writeUInt16LE(day, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(compressed.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(name.length, 26);
    local.writeUInt16LE(0, 28);
    chunks.push(local, name, compressed);

    const header = Buffer.alloc(46);
    header.writeUInt32LE(0x02014b50, 0);
    header.writeUInt16LE(20, 4);
    header.writeUInt16LE(20, 6);
    header.writeUInt16LE(0x0800, 8);
    header.writeUInt16LE(8, 10);
    header.writeUInt16LE(time, 12);
    header.writeUInt16LE(day, 14);
    header.writeUInt32LE(crc, 16);
    header.writeUInt32LE(compressed.length, 20);
    header.writeUInt32LE(data.length, 24);
    header.writeUInt16LE(name.length, 28);
    header.writeUInt16LE(0, 30);
    header.writeUInt16LE(0, 32);
    header.writeUInt16LE(0, 34);
    header.writeUInt16LE(0, 36);
    header.writeUInt32LE(0, 38);
    header.writeUInt32LE(offset, 42);
    central.push(header, name);

    offset += local.length + name.length + compressed.length;
  }
  const centralDirectory = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(0, 4);
  end.writeUInt16LE(0, 6);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(centralDirectory.length, 12);
  end.writeUInt32LE(offset, 16);
  end.writeUInt16LE(0, 20);
  return Buffer.concat([...chunks, centralDirectory, end]);
}

function zipEntryNames(zip) {
  let eocd = -1;
  for (let index = zip.length - 22; index >= 0; index -= 1) {
    if (zip.readUInt32LE(index) === 0x06054b50) {
      eocd = index;
      break;
    }
  }
  if (eocd < 0) fail('zip 缺少 EOCD');
  const count = zip.readUInt16LE(eocd + 10);
  let pointer = zip.readUInt32LE(eocd + 16);
  const names = [];
  for (let index = 0; index < count; index += 1) {
    if (zip.readUInt32LE(pointer) !== 0x02014b50) fail('zip 中央目录损坏');
    const nameLength = zip.readUInt16LE(pointer + 28);
    const extraLength = zip.readUInt16LE(pointer + 30);
    const commentLength = zip.readUInt16LE(pointer + 32);
    names.push(zip.subarray(pointer + 46, pointer + 46 + nameLength).toString('utf8'));
    pointer += 46 + nameLength + extraLength + commentLength;
  }
  return names;
}

const VERSION = readVersion();
if (EXPECTED_VERSION && EXPECTED_VERSION !== VERSION) {
  fail(`EXPECTED_VERSION=${EXPECTED_VERSION} 与 Version.swift 的 ${VERSION} 不一致`);
}

const tauriConf = JSON.parse(fs.readFileSync(path.join(ROOT, 'windows/tauri.conf.json'), 'utf8'));
if (tauriConf.version !== VERSION) {
  fail(`windows/tauri.conf.json 版本 ${tauriConf.version} 与 Version.swift 的 ${VERSION} 不一致`);
}
const cargoToml = fs.readFileSync(path.join(ROOT, 'windows/Cargo.toml'), 'utf8');
const cargoVersion = (cargoToml.match(/^version = "([^"]+)"/m) || [])[1];
if (cargoVersion !== VERSION) {
  fail(`windows/Cargo.toml 版本 ${cargoVersion} 与 Version.swift 的 ${VERSION} 不一致`);
}
const mcpCargoToml = fs.readFileSync(path.join(ROOT, 'mcp/Cargo.toml'), 'utf8');
const mcpVersion = (mcpCargoToml.match(/^version = "([^"]+)"/m) || [])[1];
if (mcpVersion !== VERSION) {
  fail(`mcp/Cargo.toml 版本 ${mcpVersion} 与 Version.swift 的 ${VERSION} 不一致`);
}
if (process.platform !== 'win32' || process.arch !== 'x64') {
  fail(`Windows 便携版必须在 Windows x64 上构建（当前 ${process.platform}/${process.arch}）`);
}

run('cargo', ['build', '--release', '--locked', '--manifest-path', 'windows/Cargo.toml', '--bin', 'soul-note-cli']);
run('cargo', ['build', '--release', '--locked', '--manifest-path', 'windows/Cargo.toml', '--features', 'gui', '--bin', 'soul-note']);
run('cargo', ['build', '--release', '--locked', '--manifest-path', 'mcp/Cargo.toml']);

const binaries = [
  {
    name: 'soul-note.exe',
    source: path.join(ROOT, 'windows/target/release/soul-note.exe'),
    note: '桌面应用：托盘常驻，管理器窗口 + 多张桌面/悬浮便签',
  },
  {
    name: 'soul-note-cli.exe',
    source: path.join(ROOT, 'windows/target/release/soul-note-cli.exe'),
    note: '命令行：list / get / create / update / archive / trash / restore / delete / status',
  },
  {
    name: 'soul-note-mcp.exe',
    source: path.join(ROOT, 'mcp/target/release/soul-note-mcp.exe'),
    note: 'MCP（stdio）适配程序：由 MCP 客户端按需启动，调用同目录 soul-note-cli.exe',
  },
];
for (const binary of binaries) {
  if (!fs.existsSync(binary.source)) fail(`缺少构建产物 ${binary.source}`);
}

const stage = path.join(ROOT, 'build/windows-x64');
fs.rmSync(stage, { recursive: true, force: true });
fs.mkdirSync(stage, { recursive: true });
for (const binary of binaries) {
  fs.copyFileSync(binary.source, path.join(stage, binary.name));
}
fs.copyFileSync(path.join(ROOT, 'LICENSE'), path.join(stage, 'LICENSE'));

fs.mkdirSync(path.join(ROOT, '.cache'), { recursive: true });
const validationDir = fs.mkdtempSync(path.join(ROOT, '.cache/package-validation-'));
// fail() 直接退出时不会执行 finally，退出前也要同步清理本轮校验目录。
const cleanupValidation = () => fs.rmSync(validationDir, { recursive: true, force: true });
process.once('exit', cleanupValidation);
const validationEnv = {
  ...process.env,
  SOUL_NOTE_DATA_DIR: validationDir,
};

const cli = path.join(stage, 'soul-note-cli.exe');
const versionRun = spawnSync(cli, ['--version'], { encoding: 'utf8', env: validationEnv });
if (versionRun.status !== 0 || versionRun.stdout.trim() !== VERSION) {
  fail(`soul-note-cli.exe --version 输出 ${JSON.stringify(versionRun.stdout)} 与 Version.swift 的 ${VERSION} 不一致`);
}
const listRun = spawnSync(cli, ['list', '--json'], { encoding: 'utf8', env: validationEnv });
if (listRun.status !== 0) fail(`soul-note-cli.exe list --json 退出码 ${listRun.status}：${listRun.stderr}`);
try {
  const report = JSON.parse(listRun.stdout);
  if (report.version !== 1 || !Array.isArray(report.notes)) fail('list --json 形状不符合 version=1');
} catch (error) {
  fail(`soul-note-cli.exe list --json 输出不是 JSON：${error.message}`);
}
const statusRun = spawnSync(cli, ['status'], { encoding: 'utf8', env: validationEnv });
if (statusRun.status !== 0) fail(`soul-note-cli.exe status 退出码 ${statusRun.status}：${statusRun.stderr}`);
try {
  const report = JSON.parse(statusRun.stdout);
  if (report.ok !== true || report.version !== VERSION || report.platform !== 'win32' || report.shape !== 'tauri') {
    fail('status JSON 形状或版本不符合预期');
  }
} catch (error) {
  fail(`soul-note-cli.exe status 输出不是 JSON：${error.message}`);
}

const mcp = path.join(stage, 'soul-note-mcp.exe');
const mcpRun = spawnSync(mcp, ['--mcp-list'], { encoding: 'utf8' });
if (mcpRun.status !== 0) fail(`soul-note-mcp.exe --mcp-list 退出码 ${mcpRun.status}：${mcpRun.stderr}`);
let toolNames;
try {
  toolNames = JSON.parse(mcpRun.stdout).map((tool) => tool.name).sort();
} catch (error) {
  fail(`soul-note-mcp.exe --mcp-list 输出不是 JSON：${error.message}`);
}
const expectedTools = [
  'soulnote_archive',
  'soulnote_create',
  'soulnote_delete',
  'soulnote_get',
  'soulnote_list',
  'soulnote_restore',
  'soulnote_status',
  'soulnote_trash',
  'soulnote_unarchive',
  'soulnote_update',
];
if (toolNames.join(',') !== expectedTools.join(',')) {
  fail(`MCP 工具清单不符：${toolNames.join(',')}`);
}
process.off('exit', cleanupValidation);
cleanupValidation();

const readme = `SoulNote ${VERSION} — Windows x64 便携版（未签名预览）
============================================================

支持：Windows 10 1903+ / Windows 11，仅 x64。不提供 ARM64、MSI、代码签名与自动更新。
运行时：需要 Microsoft Edge WebView2 Runtime（Windows 11 自带；Windows 10 通常随 Edge 安装，
缺失时请从微软官网安装：https://developer.microsoft.com/microsoft-edge/webview2/）。
包内 exe 已静态链接 C 运行库，不需要另装 VC++ Redistributable。
未签名：首次运行可能被 SmartScreen 拦下，点「更多信息」→「仍要运行」。本工具不联网，
不需要管理员权限。

压缩包内文件
------------
soul-note.exe        桌面应用：托盘常驻；管理器管理多条便签，便签可以贴在桌面层、悬浮或隐藏。
soul-note-cli.exe    命令行（JSON 输出）：list / get / create / update / archive / trash /
                     restore / delete / status；加 --json 仍输出 JSON。
soul-note-mcp.exe    MCP（stdio）适配程序：由 MCP 客户端按需启动，默认调用同目录的
                     soul-note-cli.exe（可用环境变量 SOUL_NOTE_CLI 覆盖）。
LICENSE              AGPL-3.0-only 许可证全文。
README.txt           本文件。

使用
----
1. 解压到任意目录（不需要安装）。
2. 双击 soul-note.exe：管理器窗口出现，托盘保留图标。关闭管理器只隐藏窗口；从托盘菜单
   选择「退出」才会结束程序。托盘菜单还有「新建便签」和「打开管理器」。
3. 管理器里可以搜索标题与正文、按全部/桌面上的/已归档/回收站筛选；选中便签后修改标题、
   正文、颜色和显示位置。归档与移到回收站都可通过对应筛选页取回/恢复，永久删除必须
   在自定义确认框中再次确认。
4. 便签窗口无边框：拖动顶部空白/点点处移动，右下角手柄缩放；右上角按钮打开管理器或
   打开菜单（新建、显示位置、归档、移到回收站）。桌面便签在失去焦点时沉到桌面层，
   被点击编辑时临时浮起；悬浮便签始终在其他应用上方。
5. 数据只保存在本机：
     %APPDATA%\\SoulNote\\notes.json
   可用环境变量 SOUL_NOTE_DATA_DIR 指定其他目录（CLI、GUI、MCP 必须使用同一目录）。

命令行
------
  .\\soul-note-cli.exe status
  .\\soul-note-cli.exe list --filter all --query 咖啡
  .\\soul-note-cli.exe create --title "购物清单" --body "咖啡豆\\n燕麦奶" --color amber --placement desktop
  .\\soul-note-cli.exe update 1 --title "周末采购" --color rose
  .\\soul-note-cli.exe archive 1
  .\\soul-note-cli.exe trash 1
  .\\soul-note-cli.exe restore 1
  .\\soul-note-cli.exe delete 1 --yes
  .\\soul-note-cli.exe --version
退出码：0 成功 / 1 业务或存储错误 / 2 用法错误。所有命令输出紧凑 JSON；
错误形状为 {"version":1,"ok":false,"error":{"code":"...","message":"..."}}。

MCP
---
在 MCP 客户端里把 command 指向 soul-note-mcp.exe，args 为 ["--mcp-stdio"]。
  soul-note-mcp.exe --mcp-list
列出 10 个工具：
  soulnote_list / soulnote_get / soulnote_create / soulnote_update / soulnote_archive /
  soulnote_unarchive / soulnote_trash / soulnote_restore / soulnote_delete / soulnote_status
工具名与参数在 macOS 版与 Windows 版一致。永久删除必须先 trash，且 confirm 必须为 true；
未确认时返回 needs-confirm，不删除任何内容。

限制与隐私
----------
仅 x64、未签名。Windows 10 真机、多显示器、高 DPI、其他用户会话未逐一验证。
不提供云同步、账户、富文本、图片、移动端或协作。
数据只在本机读写，应用不发起网络请求、不上传遥测。

构建与许可
----------
源码与问题反馈：https://github.com/aeeo/soul-note
从源码构建（Windows x64，需 Rust 1.92+ / MSVC Build Tools / WebView2 Runtime / Node）：
  node scripts/package-windows.mjs
许可：AGPL-3.0-only。Copyright © 2026 aeeo。
`;
fs.writeFileSync(path.join(stage, 'README.txt'), readme, 'utf8');

const zipName = `SoulNote-${VERSION}-windows-x64.zip`;
const entries = [
  { name: 'soul-note-windows-x64/README.txt', data: fs.readFileSync(path.join(stage, 'README.txt')) },
  { name: 'soul-note-windows-x64/LICENSE', data: fs.readFileSync(path.join(stage, 'LICENSE')) },
  ...binaries.map((binary) => ({
    name: `soul-note-windows-x64/${binary.name}`,
    data: fs.readFileSync(path.join(stage, binary.name)),
  })),
];
const zip = buildZip(entries);
const names = zipEntryNames(zip);
const expectedNames = entries.map((entry) => entry.name).sort();
if (names.slice().sort().join('|') !== expectedNames.join('|')) {
  fail(`zip 内容校验失败：${names.join(', ')}`);
}

const dist = path.join(ROOT, 'dist');
fs.mkdirSync(dist, { recursive: true });
const zipPath = path.join(dist, zipName);
fs.writeFileSync(zipPath, zip);
const checksumPath = path.join(dist, 'SHA256SUMS-windows-x64');
fs.writeFileSync(checksumPath, `${sha256(zip)}  ${zipName}\n`, 'utf8');

console.log('\n打包完成：');
console.log(`  版本：${VERSION}（Sources/SoulNoteCore/Version.swift）`);
for (const binary of binaries) {
  const file = path.join(stage, binary.name);
  const bytes = fs.statSync(file).size;
  console.log(`  ${binary.name}  ${(bytes / 1024).toFixed(1)} KiB  sha256=${sha256(fs.readFileSync(file))}`);
}
console.log(`  ${path.relative(ROOT, path.join(stage, 'README.txt'))}  ${fs.statSync(path.join(stage, 'README.txt')).size} B`);
console.log(`  暂存目录：${path.relative(ROOT, stage)}`);
console.log(`  ${path.relative(ROOT, zipPath)}  ${(zip.length / 1024 / 1024).toFixed(2)} MiB  sha256=${sha256(zip)}`);
console.log(`  ${path.relative(ROOT, checksumPath)}`);
console.log(`  MCP 工具：${toolNames.join(', ')}`);
console.log('注意：未签名、仅 x64；结束应用请使用托盘菜单的「退出」。');
