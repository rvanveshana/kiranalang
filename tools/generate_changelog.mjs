#!/usr/bin/env node
/**
 * Dynamic, zero-dependency changelog generator driven directly by Git tags & Conventional Commits.
 * Generates:
 *   - website/src/content/docs/changelog.mdx  (--docs)
 *   - editors/vscode/CHANGELOG.md             (--vscode)
 * Usage:
 *   node tools/generate_changelog.mjs [--docs] [--vscode] [--all] [--release-tag v0.6.0]
 */

import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..');

function git(args) {
  try {
    return execFileSync('git', args, { cwd: repoRoot, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch {
    return '';
  }
}

function resolveRepoUrl() {
  try {
    const pkg = JSON.parse(fs.readFileSync(path.join(repoRoot, 'editors/vscode/package.json'), 'utf8'));
    if (pkg.repository?.url) return pkg.repository.url.replace(/\.git$/, '').replace(/\/$/, '');
  } catch {}
  const remote = git(['config', '--get', 'remote.origin.url']);
  if (remote) {
    return remote
      .replace(/^git@github\.com:/, 'https://github.com/')
      .replace(/\.git$/, '')
      .replace(/\/$/, '');
  }
  return '';
}

function parseArgs(argv) {
  const opts = { docs: false, vscode: false, releaseTag: '' };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--docs') opts.docs = true;
    else if (a === '--vscode') opts.vscode = true;
    else if (a === '--all') { opts.docs = true; opts.vscode = true; }
    else if (a === '--release-tag' && argv[i + 1]) opts.releaseTag = argv[++i];
  }
  if (!opts.docs && !opts.vscode) {
    opts.docs = true;
    opts.vscode = true;
  }
  return opts;
}

const SECTION_ORDER = [
  { key: 'feat', title: 'Features' },
  { key: 'fix', title: 'Bug Fixes' },
  { key: 'perf', title: 'Performance' },
  { key: 'docs', title: 'Documentation' },
  { key: 'other', title: 'Engineering & Tooling' },
];

function classifyCommit(subject) {
  const m = subject.match(/^([a-zA-Z]+)(?:\(([^)]+)\))?(!)?:\s*(.+)$/);
  if (!m) return { group: 'other', scope: '', breaking: false, summary: subject };
  const rawType = m[1].toLowerCase();
  const scope = m[2] || '';
  const breaking = Boolean(m[3]);
  const summary = m[4].trim();
  const group =
    rawType === 'feat' ? 'feat' :
    rawType === 'fix' ? 'fix' :
    rawType === 'perf' ? 'perf' :
    rawType === 'docs' ? 'docs' : 'other';
  return { group, scope, breaking, summary };
}

function readCommits(range) {
  const raw = git(['log', '--no-merges', '--format=%H%x1f%h%x1f%cs%x1f%s', range]);
  if (!raw) return [];
  return raw
    .split(/\r?\n/)
    .filter(Boolean)
    .map((line) => {
      const [hash, shortHash, date, subject] = line.split('\x1f');
      return { hash, shortHash, date, subject, ...classifyCommit(subject || '') };
    });
}

function escapeMdx(text) {
  return text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/\{/g, '\\{')
    .replace(/\}/g, '\\}');
}

function collectReleases(releaseTagOverride) {
  const tagsRaw = git(['tag', '--list', 'v*', '--sort=-v:refname']);
  const tags = tagsRaw ? tagsRaw.split(/\r?\n/).filter(Boolean) : [];
  const releases = [];

  // Commits after latest tag (Unreleased or pending releaseTagOverride)
  const headRange = tags.length > 0 ? `${tags[0]}..HEAD` : 'HEAD';
  const headCommits = readCommits(headRange);
  if (headCommits.length > 0) {
    const label = releaseTagOverride && !tags.includes(releaseTagOverride) ? releaseTagOverride : 'Unreleased';
    const date = git(['log', '-1', '--format=%cs', 'HEAD']) || new Date().toISOString().slice(0, 10);
    releases.push({ tag: label, isTag: label !== 'Unreleased', date, commits: headCommits });
  }

  for (let i = 0; i < tags.length; i++) {
    const tag = tags[i];
    const prev = tags[i + 1];
    const range = prev ? `${prev}..${tag}` : tag;
    const commits = readCommits(range);
    const date = git(['log', '-1', '--format=%cs', tag]) || '';
    if (commits.length > 0) {
      releases.push({ tag, isTag: true, date, commits });
    }
  }
  return releases;
}

function renderReleases(releases, repoUrl, isMdx) {
  const lines = [];
  for (const rel of releases) {
    const heading = rel.isTag && repoUrl
      ? `[${rel.tag}](${repoUrl}/releases/tag/${rel.tag})`
      : rel.tag;
    lines.push(`## ${heading}${rel.date ? ` (${rel.date})` : ''}`, '');

    const grouped = new Map(SECTION_ORDER.map((s) => [s.key, []]));
    for (const c of rel.commits) grouped.get(c.group).push(c);

    for (const sec of SECTION_ORDER) {
      const items = grouped.get(sec.key);
      if (!items || items.length === 0) continue;
      lines.push(`### ${sec.title}`, '');
      for (const c of items) {
        const cleanSummary = isMdx ? escapeMdx(c.summary) : c.summary;
        const scopePrefix = c.scope ? `**${isMdx ? escapeMdx(c.scope) : c.scope}**: ` : '';
        const breakTag = c.breaking ? '**BREAKING** ' : '';
        const refLink = repoUrl
          ? ` ([\`${c.shortHash}\`](${repoUrl}/commit/${c.hash}))`
          : ` (\`${c.shortHash}\`)`;
        lines.push(`- ${breakTag}${scopePrefix}${cleanSummary}${refLink}`);
      }
      lines.push('');
    }
  }
  if (releases.length === 0) {
    lines.push('No release history found in this Git checkout.', '');
  }
  return lines.join('\n');
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const repoUrl = resolveRepoUrl();
  const releases = collectReleases(opts.releaseTag);

  if (opts.docs) {
    const outPath = path.join(repoRoot, 'website/src/content/docs/changelog.mdx');
    const frontmatter = [
      '---',
      'title: Changelog',
      'description: Automatically generated release history for KiranaLang, CLI/LSP/DAP tooling, Native AOT backend, and VS Code extension.',
      '---',
      '',
      'All notable changes across KiranaLang releases are generated automatically from Git tags and Conventional Commits during docs and release builds.',
      '',
    ].join('\n');
    fs.writeFileSync(outPath, frontmatter + renderReleases(releases, repoUrl, true), 'utf8');
  }

  if (opts.vscode) {
    const outPath = path.join(repoRoot, 'editors/vscode/CHANGELOG.md');
    const header = [
      '# KiranaLang VS Code Extension Changelog',
      '',
      'Automatically generated from Git release tags and commits on every extension package build.',
      '',
    ].join('\n');
    fs.writeFileSync(outPath, header + renderReleases(releases, repoUrl, false), 'utf8');
  }
}

main();
