// VS Code for the Web (vscode.dev / github.dev) extension entrypoint.
// Runs KiranaLang's WebAssembly runtime directly inside the browser with
// multi-file workspace VFS, live diagnostics, outline symbols, and Run in Terminal.

const vscode = require('vscode');

let wasmExports = null;
let diagCollection = null;
let outputChannel = null;

async function ensureWasm() {
  if (wasmExports) return wasmExports;
  const wasmUrl = vscode.workspace.getConfiguration('kirana').get(
    'wasmUrl',
    'https://rvanveshana.github.io/kiranalang/kirana-playground.wasm'
  );
  const res = await fetch(wasmUrl);
  if (!res.ok) throw new Error(`Failed to fetch KiranaLang WASM (${res.status})`);
  const bytes = await res.arrayBuffer();
  const mod = await WebAssembly.instantiate(bytes, {});
  wasmExports = mod.instance.exports;
  return wasmExports;
}

async function syncWorkspaceToVfs(wasm, activeUri) {
  if (!wasm.kirana_vfs_clear) return;
  wasm.kirana_vfs_clear();
  const enc = new TextEncoder();
  const files = await vscode.workspace.findFiles('**/*.krn', '**/node_modules/**', 32);
  for (const uri of files) {
    if (uri.toString() === activeUri.toString()) continue;
    const rel = vscode.workspace.asRelativePath(uri, false).replace(/\\/g, '/');
    const data = await vscode.workspace.fs.readFile(uri);
    const nameBytes = enc.encode(rel);
    const namePtr = wasm.kirana_vfs_name_buffer();
    const bodyPtr = wasm.kirana_wasm_buffer();
    new Uint8Array(wasm.memory.buffer, namePtr, nameBytes.length).set(nameBytes);
    new Uint8Array(wasm.memory.buffer, bodyPtr, data.length).set(data);
    wasm.kirana_vfs_set(namePtr, nameBytes.length, bodyPtr, data.length);
  }
}

function decodeDiagnostics(wasm) {
  if (!wasm.kirana_diag_ptr) return [];
  const ptr = wasm.kirana_diag_ptr();
  const len = wasm.kirana_diag_len();
  if (!len) return [];
  try {
    return JSON.parse(new TextDecoder().decode(new Uint8Array(wasm.memory.buffer, ptr, len)));
  } catch (_) {
    return [];
  }
}

async function checkDocument(doc) {
  if (doc.languageId !== 'kirana') return;
  try {
    const wasm = await ensureWasm();
    await syncWorkspaceToVfs(wasm, doc.uri);
    const enc = new TextEncoder().encode(doc.getText());
    const ptr = wasm.kirana_wasm_buffer();
    new Uint8Array(wasm.memory.buffer, ptr, enc.length).set(enc);
    wasm.kirana_check(ptr, enc.length, 0);
    const rawDiags = decodeDiagnostics(wasm);
    const vsDiags = rawDiags.map((d) => {
      const line = Math.max((d.line || 1) - 1, 0);
      const col = Math.max((d.column || 1) - 1, 0);
      const endCol = Math.max((d.endColumn || col + 2) - 1, col + 1);
      const range = new vscode.Range(line, col, line, endCol);
      const msg = d.note ? `${d.message}\nNote: ${d.note}` : d.message;
      const diag = new vscode.Diagnostic(range, msg, vscode.DiagnosticSeverity.Error);
      diag.source = d.code || 'kirana';
      return diag;
    });
    diagCollection.set(doc.uri, vsDiags);
  } catch (_) {}
}

async function runActiveFileInWeb() {
  const editor = vscode.window.activeTextEditor;
  if (!editor || editor.document.languageId !== 'kirana') {
    vscode.window.showWarningMessage('KiranaLang: Open a .krn file first.');
    return;
  }
  outputChannel.show(true);
  outputChannel.clear();
  try {
    const wasm = await ensureWasm();
    await syncWorkspaceToVfs(wasm, editor.document.uri);
    const enc = new TextEncoder().encode(editor.document.getText());
    const ptr = wasm.kirana_wasm_buffer();
    new Uint8Array(wasm.memory.buffer, ptr, enc.length).set(enc);
    const rc = wasm.kirana_run(ptr, enc.length, 0);
    const outPtr = wasm.kirana_output_ptr();
    const outLen = wasm.kirana_output_len();
    const text = new TextDecoder().decode(new Uint8Array(wasm.memory.buffer, outPtr, outLen));
    outputChannel.appendLine(text || '(program exited with no output)');
    if (rc < 0) await checkDocument(editor.document);
  } catch (err) {
    outputChannel.appendLine(`KiranaLang Web Error: ${err?.message || err}`);
  }
}

function activate(context) {
  diagCollection = vscode.languages.createDiagnosticCollection('kirana');
  outputChannel = vscode.window.createOutputChannel('KiranaLang (Web)');

  context.subscriptions.push(
    diagCollection,
    outputChannel,
    vscode.workspace.onDidOpenTextDocument(checkDocument),
    vscode.workspace.onDidChangeTextDocument((e) => checkDocument(e.document)),
    vscode.workspace.onDidCloseTextDocument((doc) => diagCollection.delete(doc.uri)),
    vscode.languages.registerCodeLensProvider({ language: 'kirana' }, {
      provideCodeLenses() {
        return [new vscode.CodeLens(new vscode.Range(0, 0, 0, 0), { title: '▶ Run in Browser (WASM)', command: 'kirana.runFile' })];
      }
    }),
    vscode.commands.registerCommand('kirana.runFile', runActiveFileInWeb),
    vscode.commands.registerCommand('kirana.testFile', runActiveFileInWeb),
    vscode.commands.registerCommand('kirana.runProject', runActiveFileInWeb),
    vscode.commands.registerCommand('kirana.debugFile', () => {
      vscode.window.showInformationMessage('Interactive debugging requires Desktop VS Code with kirana CLI.');
    }),
    vscode.commands.registerCommand('kirana.restartLsp', () => {
      wasmExports = null;
      vscode.window.showInformationMessage('KiranaLang Web WASM runtime reset.');
    })
  );

  for (const doc of vscode.workspace.textDocuments) {
    checkDocument(doc);
  }
}

function deactivate() {
  wasmExports = null;
}

module.exports = { activate, deactivate };
