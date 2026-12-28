const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFile } = require('child_process');
const vscode = require('vscode');
const { LanguageClient, TransportKind } = require('vscode-languageclient/node');
const toolchain = require('./toolchain');

let client;
let outputChannel;
let profileStatusBar;
let runStatusBar;
let versionStatusBar;
let activeToolchain = null;

const STDLIB_MODULES = [
  { label: 'kirana.time', detail: 'Clocks, sleep_ms/sleep_s, deadlines, UTC calendar, ISO-8601, format_duration' },
  { label: 'kirana.math', detail: 'Math utilities (abs, min, max, clamp, pow, sqrt, gcd, lcm)' },
  { label: 'kirana.collections', detail: 'Functional collection utilities (sum, range_list, reverse, unique)' },
  { label: 'kirana.json', detail: 'JSON encode & decode' },
  { label: 'kirana.files', detail: 'File I/O, paths, and environment variables' },
  { label: 'kirana.tasks', detail: 'Concurrent tasks, channels, shared_int, shared_dict' },
  { label: 'kirana.testing', detail: 'TestSuite, assert_eq, assert_true, assert_false, assert_raises' },
  { label: 'kirana.http', detail: 'HTTP client, server, and CGI helpers' },
  { label: 'kirana.process', detail: 'Interactive subprocesses (start, write_line, read_line, read_until, kill)' },
  { label: 'kirana.buffers', detail: 'Contiguous numeric/binary buffers (i64, f64, u8)' },
  { label: 'kirana.ffi', detail: 'Native shared library FFI loader' },
  { label: 'kirana.inspect', detail: 'Runtime reflection metadata (fn_meta)' },
];

const COMPLETIONS_BY_PROFILE = {
  en: [
    ['def', 'Keyword', 'Define function'],
    ['fn', 'Keyword', 'Define function'],
    ['class', 'Keyword', 'Define class'],
    ['public', 'Keyword', 'Public visibility'],
    ['private', 'Keyword', 'Private visibility'],
    ['protected', 'Keyword', 'Protected visibility'],
    ['internal', 'Keyword', 'Internal visibility'],
    ['if', 'Keyword', 'Conditional branch'],
    ['elif', 'Keyword', 'Else-if branch'],
    ['else', 'Keyword', 'Else branch'],
    ['for', 'Keyword', 'For loop'],
    ['in', 'Keyword', 'Membership / iteration'],
    ['while', 'Keyword', 'While loop'],
    ['break', 'Keyword', 'Exit loop'],
    ['continue', 'Keyword', 'Next iteration'],
    ['pass', 'Keyword', 'No-op statement'],
    ['return', 'Keyword', 'Return from function'],
    ['yield', 'Keyword', 'Yield from generator'],
    ['try', 'Keyword', 'Try block'],
    ['except', 'Keyword', 'Catch exception'],
    ['finally', 'Keyword', 'Finally block'],
    ['raise', 'Keyword', 'Raise exception'],
    ['with', 'Keyword', 'Context manager'],
    ['as', 'Keyword', 'Alias'],
    ['import', 'Keyword', 'Import module'],
    ['from', 'Keyword', 'Import names from module'],
    ['and', 'Keyword', 'Logical AND'],
    ['or', 'Keyword', 'Logical OR'],
    ['not', 'Keyword', 'Logical NOT'],
    ['is', 'Keyword', 'Identity comparison'],
    ['global', 'Keyword', 'Declare module-level variable'],
    ['async', 'Keyword', 'Spawn concurrent task'],
    ['await', 'Keyword', 'Await task result'],
    ['true', 'Constant', 'Boolean true'],
    ['false', 'Constant', 'Boolean false'],
    ['none', 'Constant', 'None singleton'],
    ['int', 'Function', 'int(x) -> int — convert to integer'],
    ['float', 'Function', 'float(x) -> float — convert to float'],
    ['str', 'Function', 'str(x) -> str — convert to string'],
    ['string', 'TypeParameter', 'UTF-8 string type'],
    ['bool', 'Function', 'bool(x) -> bool — convert to boolean'],
    ['list', 'Function', 'list(iterable) -> list — convert to list'],
    ['tuple', 'Function', 'tuple(iterable) -> tuple — convert to tuple'],
    ['set', 'Function', 'set(iterable) -> set — convert to set'],
    ['dict', 'TypeParameter', 'Dictionary type'],
    ['any', 'TypeParameter', 'Dynamic type'],
    ['print', 'Function', 'print(value) — write formatted value to stdout'],
    ['type', 'Function', 'type(value) -> str — runtime type name'],
    ['sleep', 'Function', 'sleep(ms: int) — pause execution for ms milliseconds'],
    ['range', 'Function', 'range(stop) / range(start, stop, step) — integer sequence'],
    ['self', 'Variable', 'Current class instance'],
    ['super', 'Variable', 'Parent class reference'],
  ],
  kn: [
    ['kriya', 'Keyword', 'Define function (def)'],
    ['roopa', 'Keyword', 'Define class (class)'],
    ['saarva', 'Keyword', 'Public visibility'],
    ['swanta', 'Keyword', 'Private visibility'],
    ['vansha', 'Keyword', 'Protected visibility'],
    ['olage', 'Keyword', 'Internal visibility'],
    ['adre', 'Keyword', 'if'],
    ['inadre', 'Keyword', 'elif'],
    ['illa', 'Keyword', 'else'],
    ['prati', 'Keyword', 'for'],
    ['alli', 'Keyword', 'in'],
    ['vargu', 'Keyword', 'while'],
    ['nillu', 'Keyword', 'break'],
    ['munde', 'Keyword', 'continue'],
    ['bidu', 'Keyword', 'pass'],
    ['kodu', 'Keyword', 'return'],
    ['taru', 'Keyword', 'yield'],
    ['nodu', 'Keyword', 'try'],
    ['tappu', 'Keyword', 'except'],
    ['kone', 'Keyword', 'finally'],
    ['yese', 'Keyword', 'raise'],
    ['jote', 'Keyword', 'with'],
    ['aagi', 'Keyword', 'as'],
    ['tago', 'Keyword', 'import'],
    ['inda', 'Keyword', 'from'],
    ['mattu', 'Keyword', 'and'],
    ['athva', 'Keyword', 'or'],
    ['alla', 'Keyword', 'not'],
    ['ide', 'Keyword', 'is'],
    ['ella', 'Keyword', 'global'],
    ['asama', 'Keyword', 'async'],
    ['kaayu', 'Keyword', 'await'],
    ['houdu', 'Constant', 'true'],
    ['sullu', 'Constant', 'false'],
    ['shunya', 'Constant', 'none'],
    ['sankhye', 'Function', 'sankhye(x) -> int'],
    ['dashamsha', 'Function', 'dashamsha(x) -> float'],
    ['padya', 'Function', 'padya(x) -> str'],
    ['tarka', 'Function', 'tarka(x) -> bool'],
    ['patti', 'Function', 'patti(iterable) -> list'],
    ['gumpu', 'Function', 'gumpu(iterable) -> set'],
    ['tuple', 'Function', 'tuple(iterable) -> tuple'],
    ['mudrisu', 'Function', 'mudrisu(value) — print'],
    ['vidha', 'Function', 'vidha(value) — type'],
    ['malagu', 'Function', 'malagu(ms) — sleep'],
    ['shreni', 'Function', 'shreni(start, stop, step) — range'],
    ['tanna', 'Variable', 'self'],
    ['guru', 'Variable', 'super'],
  ],
  knu: [
    ['ಕ್ರಿಯೆ', 'Keyword', 'Define function (def)'],
    ['ರೂಪ', 'Keyword', 'Define class (class)'],
    ['ಸಾರ್ವ', 'Keyword', 'Public visibility'],
    ['ಸ್ವಂತ', 'Keyword', 'Private visibility'],
    ['ವಂಶ', 'Keyword', 'Protected visibility'],
    ['ಒಳಗೆ', 'Keyword', 'Internal visibility'],
    ['ಆದರೆ', 'Keyword', 'if'],
    ['ಇಲ್ಲದಿದ್ದರೆ', 'Keyword', 'elif'],
    ['ಇಲ್ಲ', 'Keyword', 'else'],
    ['ಪ್ರತಿ', 'Keyword', 'for'],
    ['ಅಲ್ಲಿ', 'Keyword', 'in'],
    ['ವರೆಗೆ', 'Keyword', 'while'],
    ['ನಿಲ್ಲು', 'Keyword', 'break'],
    ['ಮುಂದೆ', 'Keyword', 'continue'],
    ['ಬಿಡು', 'Keyword', 'pass'],
    ['ಕೊಡು', 'Keyword', 'return'],
    ['ತರು', 'Keyword', 'yield'],
    ['ನೋಡು', 'Keyword', 'try'],
    ['ತಪ್ಪು', 'Keyword', 'except'],
    ['ಕೊನೆ', 'Keyword', 'finally'],
    ['ಎಸೆ', 'Keyword', 'raise'],
    ['ಜೊತೆ', 'Keyword', 'with'],
    ['ಆಗಿ', 'Keyword', 'as'],
    ['ತಗೋ', 'Keyword', 'import'],
    ['ಇಂದ', 'Keyword', 'from'],
    ['ಮತ್ತು', 'Keyword', 'and'],
    ['ಅಥವಾ', 'Keyword', 'or'],
    ['ಅಲ್ಲ', 'Keyword', 'not'],
    ['ಇದೆ', 'Keyword', 'is'],
    ['ಎಲ್ಲ', 'Keyword', 'global'],
    ['ಅಸಮ', 'Keyword', 'async'],
    ['ಕಾಯು', 'Keyword', 'await'],
    ['ಸರಿ', 'Constant', 'true'],
    ['ಸುಳ್ಳು', 'Constant', 'false'],
    ['ಶೂನ್ಯ', 'Constant', 'none'],
    ['ಸಂಖ್ಯೆ', 'Function', 'ಸಂಖ್ಯೆ(x) -> int'],
    ['ದಶಾಂಶ', 'Function', 'ದಶಾಂಶ(x) -> float'],
    ['ಪಠ್ಯ', 'Function', 'ಪಠ್ಯ(x) -> str'],
    ['ತರ್ಕ', 'Function', 'ತರ್ಕ(x) -> bool'],
    ['ಪಟ್ಟಿ', 'Function', 'ಪಟ್ಟಿ(iterable) -> list'],
    ['ಗುಂಪು', 'Function', 'ಗುಂಪು(iterable) -> set'],
    ['ಮುದ್ರಿಸು', 'Function', 'ಮುದ್ರಿಸು(value) — print'],
    ['ವಿಧ', 'Function', 'ವಿಧ(value) — type'],
    ['ಮಲಗು', 'Function', 'ಮಲಗು(ms) — sleep'],
    ['ಶ್ರೇಣಿ', 'Function', 'ಶ್ರೇಣಿ(start, stop, step) — range'],
    ['ತನ್ನ', 'Variable', 'self'],
  ],
};

const MEMBER_COMPLETIONS_BY_PROFILE = {
  en: [
    ['length', 'length() -> int'],
    ['append', 'list.append(item)'],
    ['insert', 'list.insert(index, item)'],
    ['remove', 'remove(item)'],
    ['contains', 'contains(item) -> bool'],
    ['clear', 'clear()'],
    ['pop', 'pop() / dict.pop(key)'],
    ['count', 'list.count() -> int'],
    ['sort', 'list.sort()'],
    ['reverse', 'list.reverse()'],
    ['get', 'dict.get(key)'],
    ['update', 'dict.update(key, value)'],
    ['keys', 'dict.keys() -> list'],
    ['values', 'dict.values() -> list'],
    ['items', 'dict.items() -> list'],
    ['union', 'set.union(other) -> set'],
    ['intersection', 'set.intersection(other) -> set'],
    ['difference', 'set.difference(other) -> set'],
    ['upper', 'str.upper() -> str'],
    ['lower', 'str.lower() -> str'],
    ['strip', 'str.strip() -> str'],
    ['find', 'str.find(sub) -> int'],
    ['replace', 'str.replace(old, new) -> str'],
    ['split', 'str.split(sep) -> list[str]'],
    ['join', 'str.join(items) -> str'],
  ],
  kn: [
    ['gatra', 'gatra() -> int (length)'],
    ['serisu', 'serisu(item) (append)'],
    ['haku', 'haku(index, item) (insert)'],
    ['tegi', 'tegi(item) (remove)'],
    ['olagide', 'olagide(item) -> bool (contains)'],
    ['khaali', 'khaali() (clear)'],
    ['kithu', 'kithu() (pop)'],
    ['enisu', 'enisu() -> int (count)'],
    ['jodisu', 'jodisu() (sort)'],
    ['ultha', 'ultha() (reverse)'],
    ['tago', 'dict.tago(key) (get)'],
    ['badala', 'dict.badala(key, val) (update)'],
    ['kili', 'dict.kili() (keys)'],
    ['bele', 'dict.bele() (values)'],
    ['jodi', 'dict.jodi() (items)'],
    ['koodu', 'set.koodu(other) (union)'],
    ['ondu', 'set.ondu(other) (intersection)'],
    ['bere', 'set.bere(other) (difference)'],
    ['doddu', 'str.doddu() (upper)'],
    ['chikku', 'str.chikku() (lower)'],
    ['kadi', 'str.kadi() (strip)'],
    ['huduk', 'str.huduk(sub) (find)'],
    ['badla', 'str.badla(old, new) (replace)'],
    ['ode', 'str.ode(sep) (split)'],
    ['jote', 'str.jote(items) (join)'],
  ],
  knu: [
    ['ಗಾತ್ರ', 'ಗಾತ್ರ() -> int (length)'],
    ['ಸೇರಿಸು', 'ಸೇರಿಸು(item) (append)'],
    ['ಹಾಕು', 'ಹಾಕು(index, item) (insert)'],
    ['ತೆಗೆ', 'ತೆಗೆ(item) (remove)'],
    ['ಒಳಗಿದೆ', 'ಒಳಗಿದೆ(item) -> bool (contains)'],
    ['ಖಾಲಿ', 'ಖಾಲಿ() (clear)'],
    ['ಕಿತ್ತು', 'ಕಿತ್ತು() (pop)'],
    ['ಎಣಿಸು', 'ಎಣಿಸು() -> int (count)'],
    ['ಜೋಡಿಸು', 'ಜೋಡಿಸು() (sort)'],
    ['ಉಲ್ಟಾ', 'ಉಲ್ಟಾ() (reverse)'],
    ['ತಗೋ', 'dict.ತಗೋ(key) (get)'],
    ['ನವೀಕರಿಸು', 'dict.ನವೀಕರಿಸು(key, val) (update)'],
    ['ಕೀಲಿ', 'dict.ಕೀಲಿ() (keys)'],
    ['ಬೆಲೆ', 'dict.ಬೆಲೆ() (values)'],
    ['ಜೋಡಿ', 'dict.ಜೋಡಿ() (items)'],
    ['ಕೂಡು', 'set.ಕೂಡು(other) (union)'],
    ['ಒಂದು', 'set.ಒಂದು(other) (intersection)'],
    ['ಬೇರೆ', 'set.ಬೇರೆ(other) (difference)'],
    ['ದೊಡ್ಡದು', 'str.ದೊಡ್ಡದು() (upper)'],
    ['ಚಿಕ್ಕದು', 'str.ಚಿಕ್ಕದು() (lower)'],
    ['ಕಡಿ', 'str.ಕಡಿ() (strip)'],
    ['ಹುಡುಕು', 'str.ಹುಡುಕು(sub) (find)'],
    ['ಬದಲಿಸು', 'str.ಬದಲಿಸು(old, new) (replace)'],
    ['ಒಡೆ', 'str.ಒಡೆ(sep) (split)'],
    ['ಜೊತೆ', 'str.ಜೊತೆ(items) (join)'],
  ],
};

function detectProfile(document) {
  if (!document || document.lineCount === 0) return 'en';
  const first = document.lineAt(0).text;
  const m = first.match(/^\s*#\s*kirana\s*:\s*language\s*=\s*(en|kn|knu)\b/i);
  return m ? m[1].toLowerCase() : 'en';
}

function findProjectRoot(filePath) {
  let dir = path.dirname(filePath);
  for (let i = 0; i < 16; i++) {
    if (fs.existsSync(path.join(dir, 'kirana.json'))) {
      return dir;
    }
    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  const folder = vscode.workspace.getWorkspaceFolder(vscode.Uri.file(filePath));
  return folder ? folder.uri.fsPath : path.dirname(filePath);
}

function getActiveProjectRoot() {
  const editor = vscode.window.activeTextEditor;
  if (editor && editor.document.uri.scheme === 'file') {
    return findProjectRoot(editor.document.fileName);
  }
  return vscode.workspace.workspaceFolders?.[0]?.uri.fsPath || null;
}

async function refreshToolchain(promptIfMissing = false) {
  const root = getActiveProjectRoot();
  activeToolchain = await toolchain.resolveToolchain(root);
  updateStatusBar(vscode.window.activeTextEditor);

  if (promptIfMissing && !activeToolchain.installed) {
    if (activeToolchain.pinnedTag) {
      const action = await vscode.window.showWarningMessage(
        `This project pins KiranaLang ${activeToolchain.pinnedTag} in kirana.json, which is not installed yet.`,
        `Install ${activeToolchain.pinnedTag}`,
        'Choose Another Version'
      );
      if (action === `Install ${activeToolchain.pinnedTag}`) {
        await installAndActivateVersion(activeToolchain.pinnedTag, false);
      } else if (action === 'Choose Another Version') {
        await manageToolchainCommand();
      }
    } else {
      const action = await vscode.window.showWarningMessage(
        'KiranaLang CLI was not found on your system.',
        'Install Latest KiranaLang',
        'Select Existing Binary'
      );
      if (action === 'Install Latest KiranaLang') {
        await updateToLatestCommand();
      } else if (action === 'Select Existing Binary') {
        await selectCustomBinaryCommand();
      }
    }
  }
  return activeToolchain;
}

async function getCliPath() {
  if (!activeToolchain || !activeToolchain.installed) {
    await refreshToolchain(false);
  }
  return activeToolchain?.cliPath || vscode.workspace.getConfiguration('kirana').get('cliPath', 'kirana');
}

// Run kirana directly via ProcessExecution (never hijacked by Python .venv shell activation!)
async function executeKiranaTask(subcommand, useProjectEntry = false) {
  const editor = vscode.window.activeTextEditor;
  if (!editor && !useProjectEntry) {
    vscode.window.showWarningMessage('KiranaLang: Open a .krn file first.');
    return;
  }
  if (editor && editor.document.isUntitled && !useProjectEntry) {
    vscode.window.showWarningMessage('KiranaLang: Save the .krn file before running.');
    return;
  }
  if (editor && editor.document.isDirty) {
    await editor.document.save();
  }

  const filePath = editor ? editor.document.fileName : null;
  const cwd = filePath
    ? findProjectRoot(filePath)
    : (vscode.workspace.workspaceFolders?.[0]?.uri.fsPath || process.cwd());
  const cli = await getCliPath();
  if (!activeToolchain || !activeToolchain.installed) {
    await refreshToolchain(true);
    if (!activeToolchain || !activeToolchain.installed) return;
  }
  const args = useProjectEntry ? [subcommand] : [subcommand, filePath];
  const label = useProjectEntry
    ? `kirana ${subcommand} (project)`
    : `kirana ${subcommand} ${path.basename(filePath)}`;

  const execution = new vscode.ProcessExecution(cli, args, { cwd });
  const scope = (filePath && vscode.workspace.getWorkspaceFolder(vscode.Uri.file(filePath))) || vscode.TaskScope.Workspace;
  const task = new vscode.Task(
    { type: 'kirana', command: subcommand },
    scope,
    label,
    'KiranaLang',
    execution
  );
  task.presentationOptions = {
    reveal: vscode.TaskRevealKind.Always,
    panel: vscode.TaskPanelKind.Dedicated,
    clear: true,
    focus: subcommand === 'debug',
    showReuseMessage: false,
  };
  await vscode.tasks.executeTask(task);
}

// Native DocumentFormattingEditProvider powered by `kirana fmt` (supports Shift+Alt+F & Format on Save)
async function formatDocumentWithCli(document) {
  const cli = await getCliPath();
  return new Promise((resolve) => {
    const tmpFile = path.join(os.tmpdir(), `kirana-fmt-${Date.now()}-${Math.random().toString(36).slice(2)}.krn`);
    try {
      fs.writeFileSync(tmpFile, document.getText(), 'utf8');
    } catch (_) {
      return resolve([]);
    }
    execFile(cli, ['fmt', tmpFile], { timeout: 8000 }, (err) => {
      try {
        if (err) {
          outputChannel?.appendLine(`[fmt] ${err.message}`);
          return resolve([]);
        }
        const formatted = fs.readFileSync(tmpFile, 'utf8');
        if (formatted === document.getText()) return resolve([]);
        const fullRange = new vscode.Range(
          document.positionAt(0),
          document.positionAt(document.getText().length)
        );
        resolve([vscode.TextEdit.replace(fullRange, formatted)]);
      } catch (_) {
        resolve([]);
      } finally {
        try { fs.unlinkSync(tmpFile); } catch (_) {}
      }
    });
  });
}

function extractDocumentSymbols(text) {
  const seen = new Set();
  const items = [];
  const methods = [];
  for (const m of text.matchAll(/(?:public|private|protected|internal|saarva|swanta|vansha|olage|ಸಾರ್ವ|ಸ್ವಂತ|ವಂಶ|ಒಳಗೆ)?\s*(?:def|fn|function|kriya|ಕ್ರಿಯೆ)\s+([\w\u0C80-\u0CFF]+)\s*\(([^)]*)\)/g)) {
    const name = m[1], params = m[2].trim();
    if (!seen.has('fn:' + name)) {
      seen.add('fn:' + name);
      const ci = new vscode.CompletionItem(name, vscode.CompletionItemKind.Function);
      ci.detail = `${name}(${params})`;
      items.push(ci);
      methods.push(ci);
    }
  }
  for (const m of text.matchAll(/(?:class|roopa|ರೂಪ)\s+([\w\u0C80-\u0CFF]+)/g)) {
    if (!seen.has('cls:' + m[1])) {
      seen.add('cls:' + m[1]);
      const ci = new vscode.CompletionItem(m[1], vscode.CompletionItemKind.Class);
      ci.detail = 'class';
      items.push(ci);
    }
  }
  for (const m of text.matchAll(/^\s*([\w\u0C80-\u0CFF]+)\s*(?::[^=]+)?=/gm)) {
    if (!seen.has('var:' + m[1])) {
      seen.add('var:' + m[1]);
      const ci = new vscode.CompletionItem(m[1], vscode.CompletionItemKind.Variable);
      ci.detail = 'local';
      items.push(ci);
    }
  }
  return { items, methods };
}

class KiranaCompletionProvider {
  provideCompletionItems(document, position) {
    const profile = detectProfile(document);
    const linePrefix = document.lineAt(position).text.slice(0, position.character);
    const { items: docItems, methods: docMethods } = extractDocumentSymbols(document.getText());

    // Member completions after `.`
    if (/\.[\w\u0C80-\u0CFF]*$/.test(linePrefix)) {
      const members = (MEMBER_COMPLETIONS_BY_PROFILE[profile] || MEMBER_COMPLETIONS_BY_PROFILE.en).map(([label, detail]) => {
        const ci = new vscode.CompletionItem(label, vscode.CompletionItemKind.Method);
        ci.detail = detail;
        return ci;
      });
      return [...docMethods, ...members];
    }

    // Strict profile-isolated keywords, types, builtins, conversions, and stdlib modules
    const base = (COMPLETIONS_BY_PROFILE[profile] || COMPLETIONS_BY_PROFILE.en).map(([label, kindName, detail]) => {
      const ci = new vscode.CompletionItem(label, vscode.CompletionItemKind[kindName] ?? vscode.CompletionItemKind.Text);
      ci.detail = detail;
      return ci;
    });
    const modules = STDLIB_MODULES.map((m) => {
      const ci = new vscode.CompletionItem(m.label, vscode.CompletionItemKind.Module);
      ci.detail = m.detail;
      return ci;
    });
    return [...docItems, ...base, ...modules];
  }
}

class KiranaHoverProvider {
  provideHover(document, position) {
    const range = document.getWordRangeAtPosition(position, /[\w\u0C80-\u0CFF.]+/);
    if (!range) return null;
    const word = document.getText(range);
    const mod = STDLIB_MODULES.find((m) => m.label === word);
    if (mod) {
      return new vscode.Hover(new vscode.MarkdownString(`**\`${mod.label}\`** — ${mod.detail}`));
    }
    const profile = detectProfile(document);
    const entry = (COMPLETIONS_BY_PROFILE[profile] || COMPLETIONS_BY_PROFILE.en).find(([label]) => label === word);
    if (entry) {
      return new vscode.Hover(new vscode.MarkdownString(`**\`${entry[0]}\`** *(${entry[1]})*\n\n${entry[2]}`));
    }
    const member = (MEMBER_COMPLETIONS_BY_PROFILE[profile] || MEMBER_COMPLETIONS_BY_PROFILE.en).find(([label]) => label === word);
    if (member) {
      return new vscode.Hover(new vscode.MarkdownString(`**\`${member[0]}\`** *(Method)*\n\n\`${member[1]}\``));
    }
    return null;
  }
}

class KiranaCodeLensProvider {
  provideCodeLenses(document) {
    if (!vscode.workspace.getConfiguration('kirana').get('enableCodeLens', true)) {
      return [];
    }
    const topRange = new vscode.Range(0, 0, 0, 0);
    const lenses = [
      new vscode.CodeLens(topRange, { title: '▶ Run', command: 'kirana.runFile', tooltip: 'Run this .krn file directly with kirana' }),
      new vscode.CodeLens(topRange, { title: '🐞 Debug', command: 'kirana.debugFile', tooltip: 'Launch interactive KiranaLang debugger' }),
      new vscode.CodeLens(topRange, { title: '✨ Format', command: 'kirana.formatFile', tooltip: 'Format this .krn file' }),
    ];
    const text = document.getText();
    if (text.includes('TestSuite') || text.includes('kirana.testing') || path.basename(document.fileName).startsWith('test_')) {
      lenses.push(new vscode.CodeLens(topRange, { title: '🧪 Run Tests', command: 'kirana.testFile', tooltip: 'Run with kirana test' }));
    }
    return lenses;
  }
}

function updateStatusBar(editor) {
  if (!profileStatusBar || !runStatusBar || !versionStatusBar) return;
  if (editor && editor.document.languageId === 'kirana') {
    const prof = detectProfile(editor.document);
    const label = prof === 'knu' ? 'knu (ಕನ್ನಡ)' : prof === 'kn' ? 'kn (Kanglish)' : 'en (English)';
    profileStatusBar.text = `$(globe) Kirana: ${label}`;
    profileStatusBar.show();
    runStatusBar.show();
    if (activeToolchain && activeToolchain.installed) {
      versionStatusBar.text = `$(rocket) Kirana v${activeToolchain.version.replace(/^v/i, '')}`;
      versionStatusBar.tooltip = `KiranaLang ${activeToolchain.version} (${activeToolchain.source})\n${activeToolchain.cliPath}\nClick to switch, install, or update version`;
      versionStatusBar.backgroundColor = undefined;
    } else {
      versionStatusBar.text = '$(warning) Install KiranaLang';
      versionStatusBar.tooltip = 'KiranaLang CLI not detected — click to install or select version';
      versionStatusBar.backgroundColor = new vscode.ThemeColor('statusBarItem.warningBackground');
    }
    versionStatusBar.show();
  } else {
    profileStatusBar.hide();
    runStatusBar.hide();
    versionStatusBar.hide();
  }
}

async function switchLanguageProfile() {
  const editor = vscode.window.activeTextEditor;
  if (!editor || editor.document.languageId !== 'kirana') {
    vscode.window.showWarningMessage('KiranaLang: Open a .krn file to switch its language profile.');
    return;
  }
  const picked = await vscode.window.showQuickPick(
    [
      { label: 'en', description: 'English profile (# kirana: language=en)' },
      { label: 'kn', description: 'Kanglish profile (# kirana: language=kn)' },
      { label: 'knu', description: 'Kannada Unicode profile (# kirana: language=knu)' },
    ],
    { placeHolder: 'Select KiranaLang language profile for this file' }
  );
  if (!picked) return;
  const header = `# kirana: language=${picked.label}`;
  const firstLine = editor.document.lineAt(0);
  await editor.edit((eb) => {
    if (/^\s*#\s*kirana\s*:\s*language\s*=/i.test(firstLine.text)) {
      eb.replace(firstLine.range, header);
    } else {
      eb.insert(new vscode.Position(0, 0), header + '\n');
    }
  });
  updateStatusBar(editor);
}

async function installAndActivateVersion(tag, alsoSetGlobal) {
  try {
    const installed = await toolchain.installReleaseVersion(tag, alsoSetGlobal);
    const root = getActiveProjectRoot();
    await toolchain.pinProjectVersion(root, installed.tag, installed.cliPath, installed.lspPath);
    await refreshToolchain(false);
    await restartLspClient();
    vscode.window.showInformationMessage(`KiranaLang ${installed.tag} installed and activated for this workspace.`);
  } catch (err) {
    vscode.window.showErrorMessage(`KiranaLang install failed: ${err?.message || err}`);
  }
}

async function installVersionCommand() {
  try {
    const releases = await vscode.window.withProgress(
      { location: vscode.ProgressLocation.Notification, title: 'KiranaLang: Fetching releases…' },
      () => toolchain.fetchReleases()
    );
    if (!releases.length) {
      vscode.window.showWarningMessage('No GitHub releases found for KiranaLang.');
      return;
    }
    const picked = await vscode.window.showQuickPick(
      releases.map((r, i) => ({
        label: r.tag,
        description: i === 0 ? 'Latest release' : (r.prerelease ? 'Pre-release' : 'Release'),
        detail: r.name,
      })),
      { placeHolder: 'Select a KiranaLang version to install into ~/.kirana/versions/' }
    );
    if (!picked) return;
    await installAndActivateVersion(picked.label, false);
  } catch (err) {
    vscode.window.showErrorMessage(`Failed to fetch KiranaLang releases: ${err?.message || err}`);
  }
}

async function updateToLatestCommand() {
  try {
    const releases = await vscode.window.withProgress(
      { location: vscode.ProgressLocation.Notification, title: 'KiranaLang: Checking latest release…' },
      () => toolchain.fetchReleases()
    );
    if (!releases.length) {
      vscode.window.showWarningMessage('No GitHub releases found for KiranaLang.');
      return;
    }
    const latest = releases[0].tag;
    await installAndActivateVersion(latest, true);
  } catch (err) {
    vscode.window.showErrorMessage(`KiranaLang update failed: ${err?.message || err}`);
  }
}

async function selectCustomBinaryCommand() {
  const picked = await vscode.window.showOpenDialog({
    canSelectMany: false,
    openLabel: 'Select kirana executable',
    filters: process.platform === 'win32' ? { Executable: ['exe'] } : undefined,
  });
  if (!picked || !picked[0]) return;
  const cliPath = picked[0].fsPath;
  const root = getActiveProjectRoot();
  const lspSibling = path.join(path.dirname(cliPath), process.platform === 'win32' ? 'kirana-lsp.exe' : 'kirana-lsp');
  await toolchain.pinProjectVersion(root, null, cliPath, fs.existsSync(lspSibling) ? lspSibling : 'kirana-lsp');
  await refreshToolchain(false);
  await restartLspClient();
  vscode.window.showInformationMessage(`KiranaLang binary set to ${cliPath}`);
}

async function manageToolchainCommand() {
  const installedList = toolchain.listInstalledVersions();
  const items = [
    { label: '$(cloud-download) Update to Latest KiranaLang Release', action: 'update', description: 'Download & set as global + project version' },
    { label: '$(versions) Install Specific Version (Per-Project)…', action: 'install', description: 'Pick any release tag (v0.5, v0.4, …)' },
    { label: '$(folder-opened) Browse for Local kirana Binary…', action: 'browse', description: 'Use a custom executable path' },
  ];
  for (const inst of installedList) {
    items.push({
      label: `$(check) Use ${inst.label}`,
      action: 'use',
      description: inst.source,
      detail: inst.cliPath,
      installed: inst,
    });
  }
  const picked = await vscode.window.showQuickPick(items, {
    placeHolder: activeToolchain?.installed
      ? `Active: KiranaLang ${activeToolchain.version} (${activeToolchain.source})`
      : 'KiranaLang not installed — choose an action',
  });
  if (!picked) return;
  if (picked.action === 'update') return updateToLatestCommand();
  if (picked.action === 'install') return installVersionCommand();
  if (picked.action === 'browse') return selectCustomBinaryCommand();
  if (picked.action === 'use' && picked.installed) {
    const root = getActiveProjectRoot();
    const tag = picked.installed.source === 'managed' ? picked.installed.label : null;
    await toolchain.pinProjectVersion(root, tag, picked.installed.cliPath, picked.installed.lspPath);
    await refreshToolchain(false);
    await restartLspClient();
    vscode.window.showInformationMessage(`Switched project to KiranaLang ${picked.installed.label}.`);
  }
}

let savedContext;

async function restartLspClient() {
  if (client) {
    await client.stop().catch(() => {});
    client = undefined;
  }
  if (savedContext) {
    await startClient(savedContext);
  }
}

async function startClient(context) {
  if (!activeToolchain) {
    await refreshToolchain(false);
  }
  const lspPath = activeToolchain?.lspPath || vscode.workspace.getConfiguration('kirana').get('lspPath', 'kirana-lsp');

  const serverOptions = {
    run: { command: lspPath, transport: TransportKind.stdio },
    debug: { command: lspPath, transport: TransportKind.stdio },
  };

  const clientOptions = {
    documentSelector: [{ scheme: 'file', language: 'kirana' }],
    outputChannel,
  };

  client = new LanguageClient('kiranaLsp', 'KiranaLang Language Server', serverOptions, clientOptions);
  context.subscriptions.push({ dispose: () => { if (client) client.stop().catch(() => {}); } });
  try {
    await client.start();
  } catch (err) {
    outputChannel.appendLine(`[lsp] '${lspPath}' not started (${err?.message || err}); using built-in completion, hover, and formatting providers.`);
  }
}

function activate(context) {
  savedContext = context;
  outputChannel = vscode.window.createOutputChannel('KiranaLang');
  context.subscriptions.push(outputChannel);

  profileStatusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 100);
  profileStatusBar.command = 'kirana.switchProfile';
  profileStatusBar.tooltip = 'Click to switch KiranaLang language profile (en / kn / knu)';

  versionStatusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 101);
  versionStatusBar.command = 'kirana.manageToolchain';

  runStatusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 102);
  runStatusBar.text = '$(play) Run Kirana';
  runStatusBar.command = 'kirana.runFile';
  runStatusBar.tooltip = 'Run active KiranaLang file (Ctrl+Alt+R)';

  context.subscriptions.push(profileStatusBar, versionStatusBar, runStatusBar);
  updateStatusBar(vscode.window.activeTextEditor);

  refreshToolchain(true).then(() => startClient(context));

  context.subscriptions.push(
    vscode.window.onDidChangeActiveTextEditor((ed) => {
      updateStatusBar(ed);
      if (ed && ed.document.languageId === 'kirana') refreshToolchain(false);
    }),
    vscode.workspace.onDidChangeTextDocument((e) => {
      if (vscode.window.activeTextEditor && e.document === vscode.window.activeTextEditor.document) {
        updateStatusBar(vscode.window.activeTextEditor);
      }
    }),
    vscode.languages.registerCodeLensProvider({ language: 'kirana' }, new KiranaCodeLensProvider()),
    vscode.languages.registerDocumentFormattingEditProvider({ language: 'kirana' }, {
      provideDocumentFormattingEdits: (document) => formatDocumentWithCli(document),
    }),
    vscode.languages.registerCompletionItemProvider(
      { language: 'kirana' },
      new KiranaCompletionProvider(),
      '.'
    ),
    vscode.languages.registerHoverProvider({ language: 'kirana' }, new KiranaHoverProvider()),
    vscode.commands.registerCommand('kirana.runFile', () => executeKiranaTask('run', false)),
    vscode.commands.registerCommand('kirana.runProject', () => executeKiranaTask('run', true)),
    vscode.commands.registerCommand('kirana.testFile', () => executeKiranaTask('test', false)),
    vscode.commands.registerCommand('kirana.checkFile', () => executeKiranaTask('check', false)),
    vscode.commands.registerCommand('kirana.debugFile', async () => {
      const editor = vscode.window.activeTextEditor;
      if (!editor || editor.document.languageId !== 'kirana') {
        vscode.window.showWarningMessage('KiranaLang: Open a .krn file to debug.');
        return;
      }
      if (editor.document.isUntitled) {
        vscode.window.showWarningMessage('KiranaLang: Save the .krn file before debugging.');
        return;
      }
      if (editor.document.isDirty) await editor.document.save();
      const folder = vscode.workspace.getWorkspaceFolder(editor.document.uri);
      await vscode.debug.startDebugging(folder, {
        type: 'kirana',
        name: `Debug ${path.basename(editor.document.fileName)}`,
        request: 'launch',
        program: editor.document.fileName,
        stopOnEntry: true,
      });
    }),
    vscode.debug.registerDebugAdapterDescriptorFactory('kirana', {
      async createDebugAdapterDescriptor() {
        const cli = await getCliPath();
        return new vscode.DebugAdapterExecutable(cli, ['dap']);
      },
    }),
    vscode.debug.registerDebugConfigurationProvider('kirana', {
      resolveDebugConfiguration(_folder, config) {
        if (!config.type && !config.request && !config.name) {
          const editor = vscode.window.activeTextEditor;
          if (editor && editor.document.languageId === 'kirana') {
            config.type = 'kirana';
            config.name = 'Debug KiranaLang File';
            config.request = 'launch';
            config.program = '${file}';
            config.stopOnEntry = true;
          }
        }
        return config;
      },
    }),
    vscode.commands.registerCommand('kirana.formatFile', async () => {
      const editor = vscode.window.activeTextEditor;
      if (!editor || editor.document.languageId !== 'kirana') {
        vscode.window.showWarningMessage('KiranaLang: Open a .krn file to format.');
        return;
      }
      const edits = await formatDocumentWithCli(editor.document);
      if (edits.length > 0) {
        const wsEdit = new vscode.WorkspaceEdit();
        wsEdit.set(editor.document.uri, edits);
        await vscode.workspace.applyEdit(wsEdit);
      }
    }),
    vscode.commands.registerCommand('kirana.switchProfile', switchLanguageProfile),
    vscode.commands.registerCommand('kirana.manageToolchain', manageToolchainCommand),
    vscode.commands.registerCommand('kirana.installVersion', installVersionCommand),
    vscode.commands.registerCommand('kirana.updateToolchain', updateToLatestCommand),
    vscode.commands.registerCommand('kirana.restartLsp', async () => {
      await refreshToolchain(false);
      await restartLspClient();
      vscode.window.showInformationMessage('KiranaLang Language Server restarted.');
    })
  );
}

function deactivate() {
  return client ? client.stop() : undefined;
}

module.exports = { activate, deactivate };
