#!/usr/bin/env node
/**
 * 仓库开发期的 MCP 薄转发：
 *   --list  → 运行原生 helper 的 --mcp-list
 *   其它    → 原样启动 helper 的 --mcp-stdio，并转发标准输入输出
 *
 * 声明与业务都在原生 helper 里；这里不复制工具 schema，不读 notes.json。
 */
import fs from 'node:fs';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PROJECT = path.dirname(HERE);
const args = process.argv.slice(2);
const listMode = args.includes('--list') || args.includes('--mcp-list');

function candidates() {
  const found = [];
  if (process.env.SOUL_NOTE_MCP) found.push(process.env.SOUL_NOTE_MCP);
  if (process.platform === 'win32') {
    found.push(path.join(PROJECT, 'build', 'windows-x64', 'soul-note-mcp.exe'));
    found.push(path.join(PROJECT, 'mcp', 'target', 'release', 'soul-note-mcp.exe'));
  } else if (process.platform === 'darwin') {
    found.push(path.join(PROJECT, 'build', 'SoulNote.app', 'Contents', 'MacOS', 'soul-note-mcp'));
    found.push(path.join(PROJECT, 'mcp', 'target', 'release', 'soul-note-mcp'));
  } else {
    found.push(path.join(PROJECT, 'mcp', 'target', 'release', 'soul-note-mcp'));
  }
  return found;
}

function cliCandidates() {
  const found = [];
  if (process.env.SOUL_NOTE_CLI) found.push(process.env.SOUL_NOTE_CLI);
  if (process.platform === 'win32') {
    found.push(path.join(PROJECT, 'build', 'windows-x64', 'soul-note-cli.exe'));
    found.push(path.join(PROJECT, 'windows', 'target', 'release', 'soul-note-cli.exe'));
    found.push(path.join(PROJECT, 'windows', 'target', 'debug', 'soul-note-cli.exe'));
  } else if (process.platform === 'darwin') {
    found.push(path.join(PROJECT, 'build', 'SoulNote.app', 'Contents', 'MacOS', 'soul-note-cli'));
    found.push(path.join(PROJECT, '.build', 'release', 'soul-note-cli'));
    found.push(path.join(PROJECT, '.build', 'debug', 'soul-note-cli'));
  } else {
    found.push(path.join(PROJECT, '.build', 'release', 'soul-note-cli'));
    found.push(path.join(PROJECT, '.build', 'debug', 'soul-note-cli'));
  }
  return found;
}

const entry = candidates().find((candidate) => fs.existsSync(candidate));
if (!entry) {
  console.error('[soul-note] 找不到原生 MCP helper；先运行项目的构建脚本，或设置 SOUL_NOTE_MCP');
  process.exit(2);
}

if (listMode) {
  const result = spawnSync(entry, ['--mcp-list'], { stdio: 'inherit' });
  process.exit(result.status ?? 1);
}

const cli = cliCandidates().find((candidate) => fs.existsSync(candidate));
const env = { ...process.env };
if (cli) {
  env.SOUL_NOTE_CLI = cli;
  env.SOUL_APP_CLI = cli;
}
const child = spawn(entry, ['--mcp-stdio'], { stdio: 'inherit', env });
child.on('error', (error) => {
  console.error(`[soul-note] 启动 MCP helper 失败：${error.message}`);
  process.exit(1);
});
child.on('exit', (code, signal) => {
  process.exit(code ?? (signal ? 1 : 0));
});
