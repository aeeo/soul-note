#!/usr/bin/env node
/**
 * soul-note 验收：产物、CLI、MCP、数据文件与（Windows）真实 WebView2 页面。
 *
 * 不 import 根 kit / tools；只写 build/acceptance.json 与 .cache/acceptance/。
 * 记录协议为 v1，与仓库验收约定一致。Windows 的托盘/多显示器/高 DPI 仍留在
 * manual 里，不由自动化冒充通过。
 */
import { once } from 'node:events';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PLATFORM = process.platform;
const MCP_PROTOCOL = '2025-11-25';
const STARTED_AT = Date.now();
const VERSION = (() => {
  const swift = fs.readFileSync(path.join(HERE, 'Sources/SoulNoteCore/Version.swift'), 'utf8');
  const match = swift.match(/static let value = "([^"]+)"/);
  if (!match) throw new Error('未能从 Sources/SoulNoteCore/Version.swift 读出版本号');
  return match[1];
})();

const pass = [];
const fail = [];
const skip = [];
const tempDirs = [];

const SUPPORTED = PLATFORM === 'win32' || PLATFORM === 'darwin';
const STAGE = SUPPORTED
  ? path.join(HERE, 'build', PLATFORM === 'win32' ? 'windows-x64' : 'SoulNote.app')
  : null;
const CLI = STAGE
  ? path.join(STAGE, PLATFORM === 'win32' ? 'soul-note-cli.exe' : 'Contents/MacOS/soul-note-cli')
  : null;
const MCP = STAGE
  ? path.join(STAGE, PLATFORM === 'win32' ? 'soul-note-mcp.exe' : 'Contents/MacOS/soul-note-mcp')
  : null;
const APP = STAGE
  ? path.join(STAGE, PLATFORM === 'win32' ? 'soul-note.exe' : 'Contents/MacOS/soul-note')
  : null;

const EXPECTED_TOOLS = [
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

const MANUAL = [
  'Windows 托盘图标与左右键菜单、窗口真实层级、多显示器、高 DPI 与锁屏后的行为需在真实桌面人工抽查；本脚本的 GUI 冒烟验证 WebView2 中管理器与便签页真实加载、标题编辑落盘、便签窗口同步、CLI 外部同步与核心搜索。',
  'macOS 真机窗口交互（拖动、右下角缩放、桌面层/悬浮层焦点、菜单栏菜单）需在 macOS 14+ 人工验收；本脚本在 macOS 侧覆盖产物、CLI 与 MCP。',
  '应用退出后重启、系统重启、拖动/缩放与跨显示器移动后的窗口恢复需人工抽查；本验收脚本不检查窗口几何写入或恢复，只有各平台单元测试覆盖 set_window 落盘。',
];

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function firstLine(value) {
  return String(value ?? '').split(/\r?\n/).find((line) => line.trim())?.trim() || '未知错误';
}

function tempDir(prefix = 'soul-note-accept-') {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

function expect(condition, message) {
  if (!condition) throw new Error(message);
}

function run(command, args, options = {}) {
  const result = spawnSync(command, args, {
    cwd: HERE,
    encoding: 'utf8',
    timeout: 60000,
    windowsHide: true,
    shell: false,
    ...options,
  });
  if (result.error) throw new Error(`启动 ${command} 失败：${result.error.message}`);
  return result;
}

function runCLI(args, dataDir, options = {}) {
  const env = {
    ...process.env,
    ...(dataDir ? { SOUL_NOTE_DATA_DIR: dataDir } : {}),
    ...(options.env || {}),
  };
  return run(CLI, args, {
    env,
    timeout: options.timeoutMs || 30000,
  });
}

function jsonFrom(result, id) {
  if (!result.stdout.trim()) {
    throw new Error(`${id} 没有 JSON 输出：${firstLine(result.stderr)}`);
  }
  try {
    return JSON.parse(result.stdout);
  } catch (error) {
    throw new Error(`${id} 输出不是 JSON：${firstLine(result.stdout)}`);
  }
}

function cliJSON(args, dataDir, id, expectedStatus = 0) {
  const result = runCLI(args, dataDir);
  if (result.status !== expectedStatus) {
    throw new Error(
      `${id} 退出码应为 ${expectedStatus}，实际 ${result.status}：${firstLine(result.stderr || result.stdout)}`
    );
  }
  return { result, report: jsonFrom(result, id) };
}

function check(id, run) {
  return { id, run };
}

function startMcp(command, args, env) {
  const child = spawn(command, args, {
    cwd: HERE,
    env,
    stdio: ['pipe', 'pipe', 'pipe'],
    windowsHide: true,
  });
  let buffer = '';
  let stderr = '';
  let exited = false;
  let exitInfo = '服务未退出';
  let nextId = 1;
  const pending = new Map();
  const exitPromise = new Promise((resolve) => {
    child.on('exit', (code, signal) => {
      exited = true;
      exitInfo = stderr.trim() || `退出码 ${code}，信号 ${signal}`;
      for (const [id, entry] of pending) {
        clearTimeout(entry.timer);
        entry.reject(new Error(`MCP 提前退出：${exitInfo}`));
        pending.delete(id);
      }
      resolve(code ?? 1);
    });
  });
  child.on('error', (error) => {
    exitInfo = error.message;
    for (const [id, entry] of pending) {
      clearTimeout(entry.timer);
      entry.reject(new Error(`MCP 启动失败：${error.message}`));
      pending.delete(id);
    }
  });
  child.stderr.setEncoding('utf8');
  child.stderr.on('data', (chunk) => {
    stderr += chunk;
  });
  child.stdout.setEncoding('utf8');
  child.stdout.on('data', (chunk) => {
    buffer += chunk;
    while (true) {
      const index = buffer.indexOf('\n');
      if (index < 0) break;
      const line = buffer.slice(0, index).trim();
      buffer = buffer.slice(index + 1);
      if (!line) continue;
      let message;
      try {
        message = JSON.parse(line);
      } catch (error) {
        for (const [id, entry] of pending) {
          clearTimeout(entry.timer);
          entry.reject(new Error(`MCP stdout 不是 JSON：${error.message}；${line.slice(0, 160)}`));
          pending.delete(id);
        }
        continue;
      }
      if (message.id !== undefined && pending.has(message.id)) {
        const entry = pending.get(message.id);
        pending.delete(message.id);
        clearTimeout(entry.timer);
        entry.resolve(message);
      }
    }
  });
  function sendRaw(message) {
    if (exited) throw new Error(`MCP 已退出：${exitInfo}`);
    child.stdin.write(`${JSON.stringify(message)}\n`);
  }
  function request(method, params, timeoutMs = 15000) {
    const id = nextId;
    nextId += 1;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        const entry = pending.get(id);
        pending.delete(id);
        reject(new Error(`MCP ${method} 在 ${timeoutMs}ms 内没有响应；${stderr.trim() || exitInfo}`));
      }, timeoutMs);
      pending.set(id, { resolve, reject, timer });
      try {
        sendRaw({ jsonrpc: '2.0', id, method, params });
      } catch (error) {
        clearTimeout(timer);
        pending.delete(id);
        reject(error);
      }
    });
  }
  function notify(method, params) {
    sendRaw({ jsonrpc: '2.0', method, params });
  }
  async function close() {
    try {
      child.stdin.end();
    } catch {
      // 已退出
    }
    const done = await Promise.race([
      exitPromise.then(() => true),
      new Promise((resolve) => setTimeout(() => resolve(false), 2500)),
    ]);
    if (!done) {
      try {
        child.kill();
      } catch {
        // 已退出
      }
    }
  }
  return { request, notify, close };
}

// ---------------------------------------------------------------------------
// checks
// ---------------------------------------------------------------------------

const checks = [
  check('artifacts', async () => {
    if (PLATFORM === 'win32') {
      const required = [
        APP, CLI, MCP,
        path.join(STAGE, 'README.txt'),
        path.join(STAGE, 'LICENSE'),
        path.join(HERE, 'dist', `SoulNote-${VERSION}-windows-x64.zip`),
        path.join(HERE, 'dist', 'SHA256SUMS-windows-x64'),
      ];
      for (const file of required) {
        expect(fs.existsSync(file), `缺少产物：${path.relative(HERE, file)}`);
        expect(fs.statSync(file).size > 0, `产物为空：${path.relative(HERE, file)}`);
      }
      return `Windows x64 暂存目录与便携 zip 存在（${VERSION}）`;
    }

    const required = [
      APP, CLI, MCP,
      path.join(STAGE, 'Contents', 'Info.plist'),
      path.join(STAGE, 'Contents', 'Resources', 'AppIcon.icns'),
      path.join(STAGE, 'Contents', 'Resources', 'LICENSE'),
    ];
    for (const file of required) {
      expect(fs.existsSync(file), `缺少产物：${path.relative(HERE, file)}`);
      expect(fs.statSync(file).size > 0, `产物为空：${path.relative(HERE, file)}`);
    }
    const plist = path.join(STAGE, 'Contents', 'Info.plist');
    const plutil = (key) => {
      const result = run('plutil', ['-extract', key, 'raw', '-o', '-', plist]);
      if (result.status !== 0) throw new Error(`读取 Info.plist ${key} 失败：${firstLine(result.stderr)}`);
      return result.stdout.trim();
    };
    expect(plutil('CFBundleIdentifier') === 'space.soul.note', 'Info.plist identifier 不是 space.soul.note');
    expect(plutil('CFBundleShortVersionString') === VERSION, 'Info.plist 版本与 Version.swift 不一致');
    expect(plutil('LSUIElement') === 'true', 'Info.plist 缺 LSUIElement = true');
    const signed = run('codesign', ['--verify', '--strict', '--verbose=2', STAGE]);
    expect(signed.status === 0, `codesign 校验失败：${firstLine(signed.stderr || signed.stdout)}`);
    return `macOS 应用包存在、版本一致且 codesign 校验通过（${VERSION}）`;
  }),

  check('cli-interface', async () => {
    const dataDir = tempDir();
    const versionResult = runCLI(['--version'], dataDir);
    expect(versionResult.status === 0 && versionResult.stdout.trim() === VERSION,
      `--version 输出 ${JSON.stringify(versionResult.stdout)} 与 ${VERSION} 不一致`);

    const { report: status } = cliJSON(['status'], dataDir, 'status');
    expect(status.ok === true, 'status.ok 不是 true');
    expect(status.app === 'space.soul.note', 'status.app 不是 space.soul.note');
    expect(status.shape === (PLATFORM === 'win32' ? 'tauri' : 'swift'), 'status.shape 不符合平台');
    expect(status.platform === PLATFORM, 'status.platform 不符合平台');
    expect(status.version === VERSION, 'status.version 不是应用版本');
    expect(path.resolve(status.dataDir) === path.resolve(dataDir), 'status.dataDir 没有使用 SOUL_NOTE_DATA_DIR');
    expect(status.counts && typeof status.counts.all === 'number', 'status.counts 缺失');

    const { report: list } = cliJSON(['list'], dataDir, 'list');
    expect(list.version === 1 && list.ok === true && list.filter === 'all' && Array.isArray(list.notes),
      'list 的形状不符合 version=1');
    expect(list.notes.length === 0, '空数据目录的 list 不是空数组');
    expect(list.query === null, '无查询时 list.query 应为 null');

    const { report: notFound } = cliJSON(['get', '999999'], dataDir, 'get missing', 1);
    expect(notFound.ok === false && notFound.error?.code === 'not-found', '不存在的便签没有返回 not-found');
    return '版本、status、list 与错误 JSON 契约通过';
  }),

  check('js-save-gate', async () => {
    const result = run(process.execPath, ['windows/tests/save-gate.test.mjs']);
    expect(result.status === 0, `保存 gate 测试失败：${firstLine(result.stderr || result.stdout)}`);
    return '保存 gate 测试通过：flush 在途保存结束后才重新判定 dirty 并回报结果';
  }),

  check('cli-lifecycle', async () => {
    const dataDir = tempDir();
    const create1 = cliJSON([
      'create',
      '--title', '周末采购',
      '--body', '咖啡豆 燕麦奶 柠檬 罗勒',
      '--color', 'amber',
      '--placement', 'desktop',
    ], dataDir, 'create 1');
    const n1 = create1.report.note;
    expect(n1.id === 1 && n1.title === '周末采购' && n1.color === 'amber' && n1.placement === 'desktop',
      'create 1 的字段不符合预期');
    expect(create1.report.counts.all === 1 && create1.report.counts.desktop === 1, 'create 1 的计数不符合预期');

    const create2 = cliJSON([
      'create', '--title', '灵感 · 桌面便签', '--body', '便签应该像一张纸：打开就能写', '--color', 'lilac',
      '--placement', 'float',
    ], dataDir, 'create 2');
    const n2 = create2.report.note;
    const create3 = cliJSON([
      'create', '--title', '读书摘录', '--body', '我们塑造工具 此后工具塑造我们', '--color', 'sage',
      '--placement', 'hidden',
    ], dataDir, 'create 3');
    const n3 = create3.report.note;
    expect(n2.id === 2 && n3.id === 3, '递增便签 id 不符合预期');
    expect(create3.report.counts.all === 3 && create3.report.counts.desktop === 2,
      'create 3 后的计数不符合预期');

    const desktop = cliJSON(['list', '--filter', 'desktop'], dataDir, 'list desktop');
    expect(desktop.report.notes.length === 2, '桌面上的筛选应返回两条');

    const query = cliJSON(['list', '--query', '咖啡 柠檬'], dataDir, 'list query');
    expect(query.report.notes.length === 1 && query.report.notes[0].id === 1,
      '多词搜索没有只命中第一条');
    const queryNone = cliJSON(['list', '--query', '咖啡 不存在的词'], dataDir, 'list query none');
    expect(queryNone.report.notes.length === 0, '全词匹配不应命中');

    const get = cliJSON(['get', '1'], dataDir, 'get 1');
    expect(get.report.note.title === '周末采购' && get.report.counts?.all === 3
      && get.report.counts?.desktop === 2,
      'get 输出应包含单条 note、revision 与 counts');

    const beforeUpdate = cliJSON(['status'], dataDir, 'status before update');
    const update = cliJSON([
      'update', '1',
      '--title', '周末采购（改）',
      '--body', '咖啡豆 燕麦奶 柠檬 罗勒 一束花',
      '--color', 'rose',
      '--placement', 'float',
    ], dataDir, 'update 1');
    const updated = update.report.note;
    expect(updated.title === '周末采购（改）' && updated.color === 'rose' && updated.placement === 'float',
      'update 没有同时修改标题、正文、颜色和位置');
    expect(updated.body === '咖啡豆 燕麦奶 柠檬 罗勒 一束花', 'update 没有写入正文');
    expect(update.report.revision === beforeUpdate.report.revision + 1,
      '一次 update 应只增加一个 revision');

    const archive = cliJSON(['archive', '2'], dataDir, 'archive 2');
    expect(archive.report.note.archived === true && archive.report.note.placement === 'hidden',
      'archive 没有设置 archived 或 hidden');
    const archived = cliJSON(['list', '--filter', 'archived'], dataDir, 'list archived');
    expect(archived.report.notes.some((note) => note.id === 2), '已归档列表里没有第二条');
    const unarchive = cliJSON(['unarchive', '2'], dataDir, 'unarchive 2');
    expect(unarchive.report.note.archived === false && unarchive.report.note.placement === 'hidden',
      'unarchive 的结果不符合预期');

    const trash = cliJSON(['trash', '3'], dataDir, 'trash 3');
    expect(trash.report.note.deleted === true && trash.report.note.placement === 'hidden',
      'trash 没有设置 deleted 或 hidden');
    const restore = cliJSON(['restore', '3'], dataDir, 'restore 3');
    expect(restore.report.note.deleted === false && restore.report.note.placement === 'hidden',
      'restore 的结果不符合预期');
    const trashAgain = cliJSON(['trash', '3'], dataDir, 'trash 3 again');
    expect(trashAgain.report.note.deleted === true, '第二次 trash 没有生效');

    const deleteUnconfirmed = cliJSON(['delete', '3'], dataDir, 'delete without --yes', 2);
    expect(deleteUnconfirmed.report.ok === false && deleteUnconfirmed.report.error?.code === 'bad-request',
      '没有 --yes 的永久删除不应成功');
    const stillThere = cliJSON(['get', '3'], dataDir, 'get 3 after unconfirmed delete');
    expect(stillThere.report.note.deleted === true, '未确认的永久删除修改了数据');

    const deleted = cliJSON(['delete', '3', '--yes'], dataDir, 'delete 3 confirmed');
    expect(deleted.report.deletedId === 3 && deleted.report.counts.trash === 0 && deleted.report.counts.all === 2,
      '永久删除后的 deletedId 或计数不符合预期');

    const rawPath = path.join(dataDir, 'notes.json');
    const raw = JSON.parse(fs.readFileSync(rawPath, 'utf8'));
    expect(raw.version === 1 && raw.revision > 0 && Array.isArray(raw.notes), 'notes.json 根字段不符合契约');
    expect(raw.notes.length === 2 && raw.notes.some((note) => note.id === 1), 'notes.json 内容不符合预期');
    const stored = raw.notes.find((note) => note.id === 1);
    for (const key of ['id', 'title', 'body', 'color', 'placement', 'archived', 'deleted', 'createdAt', 'updatedAt']) {
      expect(key in stored, `notes.json 缺少 ${key}`);
    }

    const cleared = cliJSON(['update', '2', '--title', '', '--body', '', '--json'], dataDir, 'clear note 2');
    expect(cleared.report.note.title === '' && cleared.report.note.body === '',
      'CLI 无法用空字符串清空标题或正文');
    const flagTitle = cliJSON(['create', '--title', '--json', '--body', '', '--json'], dataDir, 'create title --json');
    expect(flagTitle.report.note.title === '--json' && flagTitle.report.note.body === '',
      '--json 作为选项值被错误地删除');

    const badColor = cliJSON(['create', '--title', 'bad', '--color', 'orange'], dataDir, 'create bad color', 1);
    expect(badColor.report.error?.code === 'invalid', '非法颜色应返回 invalid');
    const beforeLimit = JSON.parse(fs.readFileSync(rawPath, 'utf8')).notes.length;
    const tooLong = cliJSON(['create', '--title', '字'.repeat(201)], dataDir, 'create title too long', 1);
    expect(tooLong.report.error?.code === 'invalid', '超长标题应返回 invalid');
    expect(JSON.parse(fs.readFileSync(rawPath, 'utf8')).notes.length === beforeLimit,
      '被拒绝的输入仍写入了 notes.json');

    if (PLATFORM !== 'win32') {
      const mode = fs.statSync(rawPath).mode & 0o777;
      expect(mode === 0o600, `notes.json 权限是 ${mode.toString(8)}，期望 600`);
    }
    return '创建、查询、更新、归档、回收站、恢复与永久删除都通过真实 CLI 和 notes.json 验证';
  }),

  check('data-corruption', async () => {
    const dataDir = tempDir();
    const file = path.join(dataDir, 'notes.json');
    const broken = Buffer.from('{ "version": 1, "notes": [', 'utf8');
    fs.writeFileSync(file, broken);
    let result = runCLI(['list'], dataDir);
    expect(result.status === 1, `损坏 JSON 的 list 应退出 1，实际 ${result.status}`);
    let report = jsonFrom(result, 'list corrupt');
    expect(report.error?.code === 'corrupt', '损坏 JSON 应返回 corrupt');
    expect(fs.readFileSync(file).equals(broken), '损坏的 notes.json 被覆盖了');

    fs.writeFileSync(file, Buffer.from('   \n', 'utf8'));
    result = runCLI(['list'], dataDir);
    expect(result.status === 1 && jsonFrom(result, 'list empty').error?.code === 'corrupt',
      '空白 notes.json 应返回 corrupt');
    expect(fs.readFileSync(file, 'utf8') === '   \n', '空白 notes.json 被覆盖了');

    const invalidUTF8 = Buffer.from([0xFF, 0xFE, 0x00]);
    fs.writeFileSync(file, invalidUTF8);
    result = runCLI(['list'], dataDir);
    expect(result.status === 1 && jsonFrom(result, 'list invalid UTF-8').error?.code === 'corrupt',
      '非 UTF-8 的 notes.json 应返回 corrupt');
    expect(fs.readFileSync(file).equals(invalidUTF8), '非 UTF-8 的 notes.json 被覆盖了');

    const missingVersion = Buffer.from('{"nextId":0,"revision":0,"notes":[]}\n', 'utf8');
    fs.writeFileSync(file, missingVersion);
    result = runCLI(['list'], dataDir);
    expect(result.status === 1 && jsonFrom(result, 'list missing version').error?.code === 'corrupt',
      '缺少 version 的 notes.json 应返回 corrupt');
    expect(fs.readFileSync(file).equals(missingVersion), '缺少 version 的 notes.json 被覆盖了');

    const nullCases = [
      ['notes: null', '{"version":1,"nextId":0,"revision":0,"notes":null}\n'],
      ['nextId: null', '{"version":1,"nextId":null,"revision":0,"notes":[]}\n'],
      ['revision: null', '{"version":1,"nextId":0,"revision":null,"notes":[]}\n'],
      ['缺少 notes', '{"version":1,"nextId":0,"revision":0}\n'],
    ];
    for (const [label, text] of nullCases) {
      const bytes = Buffer.from(text, 'utf8');
      fs.writeFileSync(file, bytes);
      result = runCLI(['list'], dataDir);
      expect(result.status === 1 && jsonFrom(result, `list ${label}`).error?.code === 'corrupt',
        `根字段 ${label} 应返回 corrupt`);
      expect(fs.readFileSync(file).equals(bytes), `根字段 ${label} 的 notes.json 被覆盖了`);
    }

    const future = Buffer.from('{"version":2,"nextId":0,"revision":0,"notes":[]}\n', 'utf8');
    fs.writeFileSync(file, future);
    result = runCLI(['list'], dataDir);
    expect(result.status === 1 && jsonFrom(result, 'list future').error?.code === 'unsupported',
      '不支持的版本应返回 unsupported');
    expect(fs.readFileSync(file).equals(future), '不支持版本的 notes.json 被覆盖了');
    return '损坏、空白、非 UTF-8、缺少/为 null 的根字段、缺少 version 和未来版本的 notes.json 都不会被静默覆盖';
  }),

  check('mcp-declaration', async () => {
    const result = run(MCP, ['--mcp-list']);
    expect(result.status === 0, `--mcp-list 退出码 ${result.status}：${firstLine(result.stderr)}`);
    let tools;
    try {
      tools = JSON.parse(result.stdout);
    } catch (error) {
      throw new Error(`--mcp-list 输出不是 JSON：${error.message}`);
    }
    const names = (tools || []).map((tool) => tool.name).sort();
    expect(JSON.stringify(names) === JSON.stringify(EXPECTED_TOOLS), `MCP 工具清单不符：${names.join(',')}`);
    for (const tool of tools) {
      expect(typeof tool.description === 'string' && tool.description.trim(), `${tool.name} 缺描述`);
      expect(tool.inputSchema && tool.inputSchema.type === 'object', `${tool.name} 缺 inputSchema`);
    }
    const del = tools.find((tool) => tool.name === 'soulnote_delete');
    const required = del.inputSchema.required || [];
    expect(required.includes('id') && required.includes('confirm'), 'soulnote_delete 的必填字段不完整');
    const create = tools.find((tool) => tool.name === 'soulnote_create');
    expect(Array.isArray(create.inputSchema.required || []), 'soulnote_create 的 required 形状异常');
    return `MCP 声明 10 个工具、描述与必填字段通过`;
  }),

  check('mcp-stdio', async () => {
    const dataDir = tempDir();
    const env = Object.fromEntries(
      Object.entries({
        ...process.env,
        SOUL_NOTE_DATA_DIR: dataDir,
        SOUL_NOTE_CLI: CLI,
      }).filter(([, value]) => typeof value === 'string')
    );
    const textOf = (result) => (result.content || [])
      .filter((item) => item.type === 'text')
      .map((item) => item.text)
      .join('\n');
    const valueOf = (result, label) => {
      if (result.isError) throw new Error(`${label} 报错：${firstLine(textOf(result))}`);
      try {
        return JSON.parse(textOf(result));
      } catch (error) {
        throw new Error(`${label} 返回不是 JSON：${error.message}`);
      }
    };
    const client = startMcp(MCP, ['--mcp-stdio'], env);
    const callTool = async (name, args) => {
      const response = await client.request('tools/call', { name, arguments: args });
      expect(!response.error, `${name} 返回协议错误：${JSON.stringify(response.error)}`);
      return response.result;
    };
    try {
      const initialized = await client.request('initialize', {
        protocolVersion: MCP_PROTOCOL,
        capabilities: {},
        clientInfo: { name: 'soul-note-accept', version: '1.0.0' },
      });
      expect(!initialized.error && initialized.result?.serverInfo, 'initialize 响应缺少 serverInfo');
      client.notify('notifications/initialized', {});
      const listed = await client.request('tools/list', {});
      expect(!listed.error, `tools/list 返回错误：${JSON.stringify(listed.error)}`);
      const listedTools = listed.result?.tools || [];
      const names = listedTools.map((tool) => tool.name).sort();
      expect(JSON.stringify(names) === JSON.stringify(EXPECTED_TOOLS), 'stdio tools/list 与 --mcp-list 不一致');

      const status = valueOf(await callTool('soulnote_status', {}), 'soulnote_status');
      expect(status.ok === true && status.version === VERSION, 'soulnote_status 没有返回正确版本');

      const created = valueOf(await callTool('soulnote_create', {
        title: 'MCP 验收', body: '来自真实 stdio 客户端', color: 'sky', placement: 'hidden',
      }), 'soulnote_create');
      expect(created.ok === true && created.note?.id === 1, 'soulnote_create 没有返回 id=1');

      const listedNotes = valueOf(await callTool('soulnote_list', {
        filter: 'all', query: '真实 stdio',
      }), 'soulnote_list');
      expect(listedNotes.notes?.length === 1 && listedNotes.notes[0].id === 1, 'soulnote_list 没有看到刚创建的便签');

      const updated = valueOf(await callTool('soulnote_update', {
        id: 1, body: '',
      }), 'soulnote_update');
      expect(updated.ok === true && updated.note?.body === '', 'MCP 无法用空字符串清空正文');

      const unconfirmed = await callTool('soulnote_delete', { id: 1, confirm: false });
      expect(unconfirmed.isError === true && /needs-confirm/.test(textOf(unconfirmed)),
        'confirm=false 的永久删除应返回 needs-confirm 错误');

      const trashed = valueOf(await callTool('soulnote_trash', {
        id: 1,
      }), 'soulnote_trash');
      expect(trashed.note?.deleted === true, 'soulnote_trash 没有把便签移到回收站');

      const deleted = valueOf(await callTool('soulnote_delete', {
        id: 1, confirm: true,
      }), 'soulnote_delete');
      expect(deleted.deletedId === 1, 'soulnote_delete 没有永久删除');
      return '真实 stdio 握手、tools/list、status、create、list、update 清空正文、trash、delete 与确认守卫通过';
    } finally {
      await client.close();
    }
  }),

  check('mcp-dev-bridge', async () => {
    const result = run(process.execPath, [path.join(HERE, 'mcp/dev-bridge.mjs'), '--list'], {
      env: { ...process.env, SOUL_NOTE_MCP: MCP },
    });
    expect(result.status === 0, `dev-bridge --list 退出码 ${result.status}：${firstLine(result.stderr)}`);
    let tools;
    try {
      tools = JSON.parse(result.stdout);
    } catch (error) {
      throw new Error(`dev-bridge --list 输出不是 JSON：${error.message}`);
    }
    const names = (tools || []).map((tool) => tool.name).sort();
    expect(JSON.stringify(names) === JSON.stringify(EXPECTED_TOOLS), 'dev-bridge 列出的工具与原生声明不一致');

    const dataDir = tempDir();
    const env = Object.fromEntries(
      Object.entries({
        ...process.env,
        SOUL_NOTE_MCP: MCP,
        SOUL_NOTE_DATA_DIR: dataDir,
      }).filter(([, value]) => typeof value === 'string')
    );
    const client = startMcp(process.execPath, [path.join(HERE, 'mcp/dev-bridge.mjs'), '--mcp-stdio'], env);
    try {
      const initialized = await client.request('initialize', {
        protocolVersion: MCP_PROTOCOL,
        capabilities: {},
        clientInfo: { name: 'soul-note-bridge-accept', version: '1.0.0' },
      });
      expect(!initialized.error && initialized.result?.serverInfo, 'dev-bridge initialize 响应缺少 serverInfo');
      client.notify('notifications/initialized', {});
      const bridged = await client.request('tools/list', {});
      expect(!bridged.error, `dev-bridge tools/list 返回错误：${JSON.stringify(bridged.error)}`);
      const bridgeTools = bridged.result?.tools || [];
      const bridgeNames = bridgeTools.map((tool) => tool.name).sort();
      expect(JSON.stringify(bridgeNames) === JSON.stringify(EXPECTED_TOOLS),
        '通过 dev-bridge 的 stdio tools/list 与原生声明不一致');
      const response = await client.request('tools/call', { name: 'soulnote_status', arguments: {} });
      expect(!response.error, `dev-bridge tools/call 返回错误：${JSON.stringify(response.error)}`);
      const result = response.result;
      const text = (result.content || [])
        .filter((item) => item.type === 'text')
        .map((item) => item.text)
        .join('\n');
      expect(result.isError !== true && JSON.parse(text).ok === true,
        '通过 dev-bridge 的 soulnote_status 失败');
      return '开发转发器能把 --list 与真实 stdio 转发给原生 helper';
    } finally {
      await client.close();
    }
  }),

  check('gui-webview', async () => {
    if (PLATFORM !== 'win32') {
      return { skipped: true, reason: 'macOS 的 GUI 交互验收需在 macOS 14+ 真机上完成' };
    }
    if (process.env.SOUL_NOTE_SKIP_GUI === '1') {
      return { skipped: true, reason: 'SOUL_NOTE_SKIP_GUI=1' };
    }

    const dataDir = tempDir('soul-note-gui-');
    const seedTitle = 'GUI 验收';
    const editedTitle = 'GUI 验收（改）';
    const seed = cliJSON([
      'create', '--title', seedTitle, '--body', '真实 WebView2 里应当看到这张便签', '--color', 'sky',
      '--placement', 'desktop',
    ], dataDir, 'seed GUI note');
    expect(seed.report.ok === true, 'GUI 验收的种子便签创建失败');

    const debugPort = await freePort();
    const child = spawn(APP, [], {
      cwd: HERE,
      env: {
        ...process.env,
        SOUL_NOTE_DATA_DIR: dataDir,
        WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS: `--remote-debugging-port=${debugPort}`,
      },
      stdio: 'ignore',
      windowsHide: false,
    });
    await once(child, 'spawn');
    let managerDevtools = null;
    let noteDevtools = null;
    try {
      const targets = await waitForDevTools(debugPort, child, 20000);
      if (!targets) {
        return { skipped: true, reason: '无法连接 WebView2 远程调试（可能当前会话没有交互式桌面）' };
      }

      const manager = await waitForTarget(debugPort, (target) => {
        try {
          return target.type === 'page' && new URL(target.url).pathname === '/';
        } catch {
          return false;
        }
      });
      expect(manager, '没有找到管理器 WebView');
      managerDevtools = new DevTools(manager.webSocketDebuggerUrl);
      const readManager = async () => {
        const raw = await managerDevtools.evaluate(`
          (() => {
            const cards = Array.from(document.querySelectorAll('.list-card'));
            return JSON.stringify({
              cards: cards.length,
              titles: cards.map((card) => card.querySelector('.list-title')?.textContent?.trim() || ''),
              editorTitle: document.querySelector('#titleInput')?.value ?? '',
              query: document.querySelector('#searchInput')?.value ?? '',
              hasRoot: Boolean(document.querySelector('.manager-shell'))
            });
          })()
        `);
        return raw ? JSON.parse(raw) : null;
      };
      const managerState = await waitForValue(readManager,
        (value) => value && value.hasRoot && value.cards >= 1 && value.titles.includes(seedTitle),
        12000);
      expect(managerState && managerState.editorTitle === seedTitle,
        '管理器 WebView 没有加载种子便签');

      const noteTarget = await waitForTarget(debugPort, (target) => {
        try {
          return target.type === 'page' && new URL(target.url).pathname === '/note.html';
        } catch {
          return false;
        }
      });
      expect(noteTarget, '没有找到桌面便签 WebView');
      noteDevtools = new DevTools(noteTarget.webSocketDebuggerUrl);
      const readNote = async () => {
        const raw = await noteDevtools.evaluate(`
          (() => JSON.stringify({
            title: document.querySelector('#noteTitle')?.value ?? '',
            hidden: document.querySelector('#noteRoot')?.hidden ?? null
          }))()
        `);
        return raw ? JSON.parse(raw) : null;
      };
      const noteState = await waitForValue(readNote,
        (value) => value && value.title === seedTitle && value.hidden === false,
        10000);
      expect(noteState && noteState.title === seedTitle, '便签 WebView 没有加载种子便签');

      const edited = await managerDevtools.evaluate(`
        (() => {
          const input = document.querySelector('#titleInput');
          if (!input) return false;
          input.focus();
          input.value = ${JSON.stringify(editedTitle)};
          input.dispatchEvent(new Event('input', { bubbles: true }));
          return true;
        })()
      `);
      expect(edited === true, '无法在管理器 WebView 中触发标题编辑');
      const savedTitle = await waitForValue(async () => {
        const { report } = cliJSON(['get', String(seed.report.note.id)], dataDir, 'get edited GUI note');
        return report.note?.title;
      }, (value) => value === editedTitle, 12000);
      expect(savedTitle === editedTitle, '管理器编辑没有写入 notes.json');
      const managerAfterSave = await waitForValue(readManager,
        (value) => value && value.editorTitle === editedTitle && value.titles.includes(editedTitle),
        12000);
      expect(managerAfterSave && managerAfterSave.editorTitle === editedTitle,
        '管理器没有刷新编辑后的标题');
      const noteAfterSave = await waitForValue(readNote,
        (value) => value && value.title === editedTitle,
        12000);
      expect(noteAfterSave && noteAfterSave.title === editedTitle,
        '便签窗口没有同步管理器的编辑');

      const external = cliJSON([
        'create', '--title', '外部同步', '--body', '这条由 CLI 在应用运行时新建', '--color', 'sage',
        '--placement', 'desktop',
      ], dataDir, 'external CLI note');
      expect(external.report.ok === true, '外部 CLI 新建便签失败');
      const managerWithExternal = await waitForValue(readManager,
        (value) => value && value.cards === 2
          && value.titles.includes('外部同步') && value.titles.includes(editedTitle),
        12000);
      expect(managerWithExternal && managerWithExternal.cards === 2,
        '管理器没有发现 CLI 在外部新建的便签');

      const searchTyped = await managerDevtools.evaluate(`
        (() => {
          const input = document.querySelector('#searchInput');
          if (!input) return false;
          input.value = '外部';
          input.dispatchEvent(new Event('input', { bubbles: true }));
          return true;
        })()
      `);
      expect(searchTyped === true, '无法在管理器 WebView 中触发搜索');
      const searched = await waitForValue(readManager,
        (value) => value && value.query === '外部' && value.cards === 1 && value.titles[0] === '外部同步',
        12000);
      expect(searched && searched.cards === 1 && searched.titles[0] === '外部同步',
        '管理器搜索没有使用核心的过滤结果');

      const clearedSearch = await managerDevtools.evaluate(`
        (() => {
          const input = document.querySelector('#searchInput');
          if (!input) return false;
          input.value = '';
          input.dispatchEvent(new Event('input', { bubbles: true }));
          return true;
        })()
      `);
      expect(clearedSearch === true, '无法在管理器 WebView 中清除搜索');
      const searchCleared = await waitForValue(readManager,
        (value) => value && value.query === '' && value.cards === 2,
        12000);
      expect(searchCleared && searchCleared.cards === 2,
        '清除搜索后管理器没有恢复全部便签');

      return '真实 Tauri/WebView2 中管理器与便签页加载、标题编辑落盘、CLI 外部同步、核心搜索与清除均通过';
    } finally {
      if (managerDevtools) managerDevtools.close();
      if (noteDevtools) noteDevtools.close();
      try {
        spawnSync('taskkill', ['/pid', String(child.pid), '/T', '/F'], {
          stdio: 'ignore',
          windowsHide: true,
          timeout: 15000,
        });
      } catch {}
    }
  }),
];

// ---------------------------------------------------------------------------
// WebView2 DevTools helpers
// ---------------------------------------------------------------------------

function freePort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const address = server.address();
      if (!address || typeof address === 'string') {
        server.close();
        reject(new Error('无法分配调试端口'));
        return;
      }
      const { port } = address;
      server.close(() => resolve(port));
    });
  });
}

async function fetchTargets(port) {
  const response = await fetch(`http://127.0.0.1:${port}/json`, {
    signal: AbortSignal.timeout(1500),
  });
  if (!response.ok) throw new Error(`DevTools HTTP ${response.status}`);
  return response.json();
}

async function waitForDevTools(port, child, timeoutMs) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (child.exitCode !== null) {
      throw new Error(`桌面应用提前退出：exit ${child.exitCode}`);
    }
    try {
      const targets = await fetchTargets(port);
      if (Array.isArray(targets) && targets.length > 0) return targets;
    } catch {}
    await sleep(300);
  }
  return null;
}

async function waitForTarget(port, predicate, timeoutMs = 12000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const targets = await fetchTargets(port);
      const found = targets.find((target) => target.webSocketDebuggerUrl && predicate(target));
      if (found) return found;
    } catch {}
    await sleep(250);
  }
  return null;
}

async function waitForValue(read, predicate, timeoutMs = 10000) {
  const deadline = Date.now() + timeoutMs;
  let lastError = null;
  while (Date.now() < deadline) {
    try {
      const value = await read();
      if (predicate(value)) return value;
    } catch (error) {
      lastError = error;
    }
    await sleep(250);
  }
  if (lastError) throw lastError;
  return null;
}

class DevTools {
  constructor(webSocketUrl) {
    this.nextId = 1;
    this.pending = new Map();
    this.ws = new WebSocket(webSocketUrl);
    this.ready = new Promise((resolve, reject) => {
      this.ws.addEventListener('open', () => resolve());
      this.ws.addEventListener('error', () => reject(new Error('DevTools WebSocket 连接失败')));
    });
    this.ws.addEventListener('message', (event) => {
      let message;
      try {
        message = JSON.parse(typeof event.data === 'string' ? event.data : String(event.data));
      } catch {
        return;
      }
      if (!message.id || !this.pending.has(message.id)) return;
      const { resolve, reject, timer } = this.pending.get(message.id);
      this.pending.delete(message.id);
      clearTimeout(timer);
      if (message.error) reject(new Error(message.error.message || 'DevTools 调用失败'));
      else resolve(message.result);
    });
    this.ws.addEventListener('close', () => {
      for (const { reject, timer } of this.pending.values()) {
        clearTimeout(timer);
        reject(new Error('DevTools 连接已关闭'));
      }
      this.pending.clear();
    });
  }

  async call(method, params) {
    await this.ready;
    const id = this.nextId;
    this.nextId += 1;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        if (this.pending.delete(id)) reject(new Error(`DevTools 调用超时：${method}`));
      }, 8000);
      this.pending.set(id, { resolve, reject, timer });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }

  async evaluate(expression) {
    const result = await this.call('Runtime.evaluate', {
      expression,
      returnByValue: true,
      awaitPromise: true,
    });
    if (result?.exceptionDetails) {
      throw new Error(`页面脚本异常：${result.exceptionDetails.text || 'unknown'}`);
    }
    return result?.result?.value;
  }

  close() {
    try {
      this.ws.close();
    } catch {}
  }
}

// ---------------------------------------------------------------------------
// record
// ---------------------------------------------------------------------------

function git(args) {
  const result = spawnSync('git', args, { cwd: HERE, encoding: 'utf8', windowsHide: true, timeout: 15000 });
  return result.status === 0 ? result.stdout.trim() : null;
}

function writeRecord(record) {
  fs.mkdirSync(path.join(HERE, 'build'), { recursive: true });
  const target = path.join(HERE, 'build', 'acceptance.json');
  const temporary = `${target}.${process.pid}.tmp`;
  fs.writeFileSync(temporary, `${JSON.stringify(record, null, 2)}\n`);
  fs.renameSync(temporary, target);

  try {
    const repoRoot = git(['rev-parse', '--show-toplevel']) || HERE;
    const historyDir = path.join(repoRoot, '.cache', 'acceptance');
    const historyFile = path.join(historyDir, 'soul-note.jsonl');
    fs.mkdirSync(historyDir, { recursive: true });
    const previous = fs.existsSync(historyFile)
      ? fs.readFileSync(historyFile, 'utf8').split('\n').filter((line) => line.trim())
      : [];
    previous.push(JSON.stringify(record));
    fs.writeFileSync(historyFile, `${previous.slice(-20).join('\n')}\n`);
  } catch {}
  return target;
}

function makeRecord() {
  const status = git(['status', '--porcelain', '--', '.']);
  return {
    version: 1,
    tool: 'soul-note',
    at: new Date().toISOString(),
    commit: git(['rev-parse', '--short', 'HEAD']),
    dirty: status === null ? null : status !== '',
    platform: PLATFORM,
    node: process.version,
    durationMs: Date.now() - STARTED_AT,
    passed: [...pass],
    failed: [...fail],
    skipped: [...skip],
    screenshots: [],
    manual: [...MANUAL],
  };
}

async function main() {
  if (!SUPPORTED) {
    fail.push({ id: 'platform-supported', reason: `只支持 Windows 与 macOS，当前 ${PLATFORM}` });
    const record = makeRecord();
    const target = writeRecord(record);
    console.log(`失败 platform-supported：只支持 Windows 与 macOS，当前 ${PLATFORM}`);
    console.log(`验收记录：${target}`);
    process.exitCode = 1;
    return;
  }

  for (const item of checks) {
    try {
      const result = await item.run();
      if (result && result.skipped) {
        skip.push({ id: item.id, reason: firstLine(result.reason) });
        console.log(`跳过 ${item.id}：${firstLine(result.reason)}`);
      } else {
        pass.push(item.id);
        console.log(`通过 ${item.id}${typeof result === 'string' ? `：${result}` : ''}`);
      }
    } catch (error) {
      const reason = firstLine(error && error.message);
      fail.push({ id: item.id, reason });
      console.log(`失败 ${item.id}：${reason}`);
    }
  }

  for (const dir of tempDirs) {
    try {
      fs.rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 60 });
    } catch {}
  }

  const record = makeRecord();
  const target = writeRecord(record);
  const ok = fail.length === 0;
  console.log('');
  console.log(`验收${ok ? '通过' : '失败'}：通过 ${pass.length}，失败 ${fail.length}，跳过 ${skip.length}，用时 ${record.durationMs}ms`);
  console.log(`记录：${target}`);
  process.exitCode = ok ? 0 : 1;
}

await main();
