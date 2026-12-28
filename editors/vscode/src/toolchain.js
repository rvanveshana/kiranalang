const fs = require('fs');
const os = require('os');
const path = require('path');
const https = require('https');
const { execFile } = require('child_process');
const vscode = require('vscode');

const REPO = 'rvanveshana/kiranalang';
const IS_WIN = process.platform === 'win32';
const EXE_EXT = IS_WIN ? '.exe' : '';

function kiranaHomeDir() {
  if (IS_WIN) {
    return path.join(process.env.LOCALAPPDATA || path.join(os.homedir(), 'AppData', 'Local'), 'kirana');
  }
  return path.join(os.homedir(), '.local', 'kirana');
}

function versionsDir() {
  return path.join(kiranaHomeDir(), 'versions');
}

function defaultBinDir() {
  return kiranaHomeDir();
}

function normalizeTag(ver) {
  const s = String(ver || '').trim();
  if (!s) return '';
  return s.startsWith('v') ? s : `v${s}`;
}

function execFileAsync(cmd, args, opts = {}) {
  return new Promise((resolve, reject) => {
    execFile(cmd, args, { timeout: 15000, ...opts }, (err, stdout, stderr) => {
      if (err) reject(Object.assign(err, { stdout, stderr }));
      else resolve({ stdout: String(stdout || ''), stderr: String(stderr || '') });
    });
  });
}

async function probeBinaryVersion(binPath) {
  try {
    const { stdout, stderr } = await execFileAsync(binPath, ['--version'], { timeout: 4000 });
    const text = (stdout + '\n' + stderr).trim();
    const m = text.match(/kirana\s+([^\s]+)/i);
    return m ? m[1] : (text.split(/\r?\n/)[0] || 'unknown');
  } catch (_) {
    return null;
  }
}

function readProjectConfig(projectRoot) {
  if (!projectRoot) return null;
  const manifestPath = path.join(projectRoot, 'kirana.json');
  if (!fs.existsSync(manifestPath)) return null;
  try {
    return { path: manifestPath, data: JSON.parse(fs.readFileSync(manifestPath, 'utf8')) };
  } catch (_) {
    return null;
  }
}

function candidateLspForCli(cliPath) {
  if (!cliPath) return 'kirana-lsp';
  if (cliPath === 'kirana' || cliPath === 'kirana.exe') return `kirana-lsp${EXE_EXT}`;
  const sibling = path.join(path.dirname(cliPath), `kirana-lsp${EXE_EXT}`);
  return fs.existsSync(sibling) ? sibling : `kirana-lsp${EXE_EXT}`;
}

function listInstalledVersions() {
  const results = [];
  const seen = new Set();

  const add = (label, cliPath, source) => {
    const norm = path.resolve(cliPath);
    if (seen.has(norm) || !fs.existsSync(norm)) return;
    seen.add(norm);
    results.push({ label, cliPath: norm, lspPath: candidateLspForCli(norm), source });
  };

  // 1. Managed per-version installs under ~/.kirana/versions/<tag>/
  const vDir = versionsDir();
  if (fs.existsSync(vDir)) {
    const entries = fs.readdirSync(vDir, { withFileTypes: true })
      .filter((d) => d.isDirectory())
      .map((d) => d.name)
      .sort()
      .reverse();
    for (const tag of entries) {
      add(tag, path.join(vDir, tag, `kirana${EXE_EXT}`), 'managed');
    }
  }

  // 2. Default global install (%LOCALAPPDATA%\kirana or ~/.local/kirana)
  add(IS_WIN ? 'global (%LOCALAPPDATA%\\kirana)' : 'global (~/.local/kirana)', path.join(defaultBinDir(), `kirana${EXE_EXT}`), 'global');

  return results;
}

// Resolve active KiranaLang toolchain for a project (installs live in LocalAppData, never inside projects):
// 1) kirana.json "kiranaVersion" -> <LocalData>/kirana/versions/<tag>/kirana
// 2) explicit VS Code setting kirana.cliPath (e.g. full executable path)
// 3) system PATH (`kirana`)
// 4) default LocalData install (%LOCALAPPDATA%\kirana or ~/.local/kirana)
// 5) repo-local zig-out/bin/kirana
async function resolveToolchain(projectRoot) {
  const cfg = vscode.workspace.getConfiguration('kirana');
  const configuredCli = (cfg.get('cliPath', '') || '').trim();
  const configuredLsp = (cfg.get('lspPath', '') || '').trim();

  const candidates = [];

  // 1. Project-pinned version in kirana.json
  const proj = readProjectConfig(projectRoot);
  if (proj && proj.data && proj.data.kiranaVersion) {
    const tag = normalizeTag(proj.data.kiranaVersion);
    const pinnedPath = path.join(versionsDir(), tag, `kirana${EXE_EXT}`);
    candidates.push({ cliPath: pinnedPath, lspPath: candidateLspForCli(pinnedPath), source: `kirana.json (${tag})`, pinnedTag: tag });
  }

  // 2. Explicit VS Code setting (full executable path or custom binary)
  if (configuredCli && configuredCli !== 'kirana' && configuredCli !== 'kirana.exe') {
    candidates.push({
      cliPath: configuredCli,
      lspPath: configuredLsp && configuredLsp !== 'kirana-lsp' ? configuredLsp : candidateLspForCli(configuredCli),
      source: 'setting (kirana.cliPath)',
    });
  }

  // 3. System PATH
  candidates.push({ cliPath: `kirana${EXE_EXT}`, lspPath: `kirana-lsp${EXE_EXT}`, source: 'PATH' });

  // 4. Default LocalData installation (%LOCALAPPDATA%\kirana or ~/.local/kirana)
  const homeBin = path.join(defaultBinDir(), `kirana${EXE_EXT}`);
  candidates.push({ cliPath: homeBin, lspPath: candidateLspForCli(homeBin), source: IS_WIN ? '%LOCALAPPDATA%\\kirana' : '~/.local/kirana' });

  // 5. Local repo build
  if (projectRoot) {
    const devBin = path.join(projectRoot, 'zig-out', 'bin', `kirana${EXE_EXT}`);
    candidates.push({ cliPath: devBin, lspPath: candidateLspForCli(devBin), source: 'zig-out/bin' });
  }

  for (const c of candidates) {
    if (path.isAbsolute(c.cliPath) && !fs.existsSync(c.cliPath)) continue;
    const version = await probeBinaryVersion(c.cliPath);
    if (version) {
      return { installed: true, version, ...c };
    }
  }

  return {
    installed: false,
    version: null,
    cliPath: configuredCli || `kirana${EXE_EXT}`,
    lspPath: configuredLsp || `kirana-lsp${EXE_EXT}`,
    source: 'not found',
    pinnedTag: proj?.data?.kiranaVersion ? normalizeTag(proj.data.kiranaVersion) : null,
  };
}

function platformAssetName() {
  if (process.platform === 'win32') return { name: 'kirana-windows-x86_64.zip', ext: 'zip' };
  if (process.platform === 'linux') {
    return {
      name: process.arch === 'arm64' ? 'kirana-linux-aarch64.tar.gz' : 'kirana-linux-x86_64.tar.gz',
      ext: 'tar.gz',
    };
  }
  if (process.platform === 'darwin') {
    return {
      name: process.arch === 'arm64' ? 'kirana-macos-aarch64.tar.gz' : 'kirana-macos-x86_64.tar.gz',
      ext: 'tar.gz',
    };
  }
  return null;
}

function fetchJson(url) {
  return new Promise((resolve, reject) => {
    const req = https.get(url, { headers: { 'User-Agent': 'kiranalang-vscode' } }, (res) => {
      if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.location) {
        return fetchJson(res.headers.location).then(resolve, reject);
      }
      if (res.statusCode !== 200) {
        return reject(new Error(`HTTP ${res.statusCode} fetching ${url}`));
      }
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (d) => { body += d; });
      res.on('end', () => {
        try { resolve(JSON.parse(body)); } catch (e) { reject(e); }
      });
    });
    req.on('error', reject);
  });
}

function downloadFile(url, destPath) {
  return new Promise((resolve, reject) => {
    const req = https.get(url, { headers: { 'User-Agent': 'kiranalang-vscode' } }, (res) => {
      if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.location) {
        return downloadFile(res.headers.location, destPath).then(resolve, reject);
      }
      if (res.statusCode !== 200) {
        return reject(new Error(`HTTP ${res.statusCode} downloading ${url}`));
      }
      const out = fs.createWriteStream(destPath);
      res.pipe(out);
      out.on('finish', () => out.close(resolve));
      out.on('error', reject);
    });
    req.on('error', reject);
  });
}

async function fetchReleases() {
  const list = await fetchJson(`https://api.github.com/repos/${REPO}/releases?per_page=15`);
  if (!Array.isArray(list)) return [];
  return list
    .filter((r) => r && !r.draft && r.tag_name)
    .map((r) => ({
      tag: r.tag_name,
      name: r.name || r.tag_name,
      prerelease: Boolean(r.prerelease),
      assets: Array.isArray(r.assets) ? r.assets : [],
    }));
}

async function installReleaseVersion(tag, alsoSetGlobal = false) {
  const assetSpec = platformAssetName();
  if (!assetSpec) {
    throw new Error(`Unsupported platform: ${process.platform}/${process.arch}`);
  }
  const normTag = normalizeTag(tag);
  const url = `https://github.com/${REPO}/releases/download/${normTag}/${assetSpec.name}`;
  const targetDir = path.join(versionsDir(), normTag);
  const tmpArchive = path.join(os.tmpdir(), `kirana-${normTag}-${Date.now()}.${assetSpec.ext}`);

  return vscode.window.withProgress(
    {
      location: vscode.ProgressLocation.Notification,
      title: `KiranaLang: Installing ${normTag}…`,
      cancellable: false,
    },
    async (progress) => {
      progress.report({ message: `Downloading ${assetSpec.name}…` });
      await downloadFile(url, tmpArchive);

      progress.report({ message: `Extracting to ${targetDir}…` });
      fs.mkdirSync(targetDir, { recursive: true });
      if (assetSpec.ext === 'zip') {
        await execFileAsync('powershell', [
          '-NoProfile',
          '-Command',
          `Expand-Archive -Force -Path '${tmpArchive.replace(/'/g, "''")}' -DestinationPath '${targetDir.replace(/'/g, "''")}'`,
        ], { timeout: 60000 });
      } else {
        await execFileAsync('tar', ['-xzf', tmpArchive, '-C', targetDir], { timeout: 60000 });
        for (const name of ['kirana', 'kirana-lsp']) {
          const p = path.join(targetDir, name);
          if (fs.existsSync(p)) fs.chmodSync(p, 0o755);
        }
      }
      try { fs.unlinkSync(tmpArchive); } catch (_) {}

      if (alsoSetGlobal) {
        progress.report({ message: `Updating ${defaultBinDir()}…` });
        const gDir = defaultBinDir();
        fs.mkdirSync(gDir, { recursive: true });
        for (const entry of fs.readdirSync(targetDir, { withFileTypes: true })) {
          const src = path.join(targetDir, entry.name);
          const dst = path.join(gDir, entry.name);
          fs.cpSync(src, dst, { recursive: true, force: true });
        }
      }

      const cliPath = path.join(targetDir, `kirana${EXE_EXT}`);
      if (!fs.existsSync(cliPath)) {
        throw new Error(`Downloaded archive did not contain kirana${EXE_EXT}`);
      }
      return { tag: normTag, cliPath, lspPath: candidateLspForCli(cliPath) };
    }
  );
}

async function pinProjectVersion(projectRoot, tag, cliPath, lspPath) {
  const cfg = vscode.workspace.getConfiguration('kirana');
  const target = vscode.workspace.workspaceFolders?.length
    ? vscode.ConfigurationTarget.Workspace
    : vscode.ConfigurationTarget.Global;
  await cfg.update('cliPath', cliPath, target);
  await cfg.update('lspPath', lspPath, target);

  if (projectRoot && tag) {
    const manifestPath = path.join(projectRoot, 'kirana.json');
    if (fs.existsSync(manifestPath)) {
      try {
        const data = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
        data.kiranaVersion = normalizeTag(tag);
        fs.writeFileSync(manifestPath, JSON.stringify(data, null, 2) + '\n', 'utf8');
      } catch (_) {}
    }
  }
}

module.exports = {
  resolveToolchain,
  listInstalledVersions,
  fetchReleases,
  installReleaseVersion,
  pinProjectVersion,
  normalizeTag,
};
