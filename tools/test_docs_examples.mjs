#!/usr/bin/env node
/**
 * Extracts and validates every ```kirana fenced code block across website/src/content/docs/.
 * - Checks syntax & semantic validity via `kirana check` on every standalone snippet.
 * - Executes self-contained snippets via `kirana run` when they do not depend on
 *   external files, live network servers, subprocesses, FFI binaries, or omitted imports.
 * Usage:
 *   node tools/test_docs_examples.mjs [--exe zig-out/bin/kirana.exe]
 */

import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..');
const docsRoot = path.join(repoRoot, 'website/src/content/docs');

function resolveExe(argv) {
  const idx = argv.indexOf('--exe');
  if (idx >= 0 && argv[idx + 1]) return path.resolve(argv[idx + 1]);
  const isWin = process.platform === 'win32';
  return path.join(repoRoot, 'zig-out/bin', isWin ? 'kirana.exe' : 'kirana');
}

function walkDocs(dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walkDocs(full, out);
    else if (/\.(md|mdx)$/i.test(entry.name)) out.push(full);
  }
  return out;
}

function extractKiranaBlocks(filePath) {
  const content = fs.readFileSync(filePath, 'utf8');
  const lines = content.split(/\r?\n/);
  const blocks = [];
  let inBlock = false;
  let startLine = 0;
  let buf = [];
  for (let i = 0; i < lines.length; i++) {
    const trimmed = lines[i].trim();
    if (!inBlock && /^```kirana\b/i.test(trimmed)) {
      inBlock = true;
      startLine = i + 2;
      buf = [];
    } else if (inBlock && trimmed === '```') {
      blocks.push({ file: path.relative(repoRoot, filePath), line: startLine, code: buf.join('\n') });
      inBlock = false;
    } else if (inBlock) {
      buf.push(lines[i]);
    }
  }
  return blocks;
}

/**
 * Snippets that intentionally illustrate syntax fragments, partial imports,
 * non-existent external files, live HTTP URLs, or FFI native libraries.
 */
function classifyBlock(code) {
  const trimmed = code.trim();
  if (!trimmed) return 'skip';
  // Intentional incomplete fragments with ellipsis or placeholder identifiers
  if (trimmed.includes('...') && !trimmed.includes('"...')) return 'skip';
  // Embedded --embedded snippets using hardware handles (lex/syntax checked; built in embedded tests)
  if (/\b(Pin|Uart|I2c|Spi|Pwm|Adc)\s*\(|\bDelay\.(ms|us)\s*\(/.test(trimmed)) return 'embedded';
  // Snippets importing non-stdlib fictional user modules (e.g. from math_utils import ...)
  const importMatches = [...trimmed.matchAll(/^(?:from|import)\s+([A-Za-z_][\w.]*)/gm)];
  for (const m of importMatches) {
    if (!m[1].startsWith('kirana.')) return 'check_syntax_only';
  }
  // Snippets depending on external network/files/FFI/processes/stdin/env
  const externalPattern = /\b(open\s*\(|kirana\.http|kirana\.net|kirana\.ffi|kirana\.process|kirana\.files|read_text|write_text|stdin_read_line|https?:\/\/|current_request)\b/;
  if (externalPattern.test(trimmed)) return 'check_only';
  // Intentional uncaught raise / error demo (no try: in snippet)
  if (/^\s*raise\b/m.test(trimmed) && !/\btry\s*:/m.test(trimmed)) return 'check_only';
  return 'run';
}

function runKirana(exe, mode, file) {
  try {
    execFileSync(exe, [mode, file], {
      cwd: repoRoot,
      encoding: 'utf8',
      timeout: 8000,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    return { ok: true, output: '' };
  } catch (err) {
    const out = ((err.stdout || '') + '\n' + (err.stderr || '')).trim();
    return { ok: false, output: out || err.message };
  }
}

function main() {
  const exe = resolveExe(process.argv.slice(2));
  if (!fs.existsSync(exe)) {
    console.error(`Kirana executable not found at ${exe}. Run 'zig build' first.`);
    process.exit(1);
  }
  const files = walkDocs(docsRoot).sort();
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'kirana-docs-test-'));
  let checked = 0;
  let executed = 0;
  let skipped = 0;
  const failures = [];

  try {
    let idx = 0;
    for (const f of files) {
      const blocks = extractKiranaBlocks(f);
      for (const b of blocks) {
        const kind = classifyBlock(b.code);
        if (kind === 'skip') {
          skipped++;
          continue;
        }
        const tmpFile = path.join(tmpDir, `doc_${idx++}.krn`);
        fs.writeFileSync(tmpFile, b.code + '\n', 'utf8');

        if (kind === 'embedded') {
          const res = runKirana(exe, 'tokens', tmpFile);
          checked++;
          if (!res.ok) {
            failures.push({ ...b, mode: 'tokens', error: res.output });
          }
          continue;
        }
        if (kind === 'check_syntax_only') {
          // Verify syntax/lexing via fmt-check/check tolerance; record only syntax errors
          const res = runKirana(exe, 'check', tmpFile);
          checked++;
          if (!res.ok && !res.output.includes('ModuleNotFoundError')) {
            failures.push({ ...b, mode: 'check', error: res.output });
          }
          continue;
        }

        const chk = runKirana(exe, 'check', tmpFile);
        checked++;
        if (!chk.ok) {
          failures.push({ ...b, mode: 'check', error: chk.output });
          continue;
        }
        if (kind === 'run') {
          const run = runKirana(exe, 'run', tmpFile);
          executed++;
          if (!run.ok) {
            failures.push({ ...b, mode: 'run', error: run.output });
          }
        }
      }
    }
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }

  console.log(`Docs Kirana blocks: ${checked} checked, ${executed} executed, ${skipped} skipped, ${failures.length} failed.`);
  for (const fail of failures) {
    console.error(`\nFAIL [${fail.mode}] ${fail.file}:${fail.line}`);
    console.error(fail.error.split('\n').slice(0, 6).join('\n'));
  }
  if (failures.length > 0) process.exit(1);
}

main();
