const fs = require('fs');
const path = require('path');
const vscode = require('vscode');
const { LanguageClient, TransportKind } = require('vscode-languageclient/node');

let client;
let runTerminal;

function quoteArg(value) {
  return `"${String(value).replace(/"/g, '\\"')}"`;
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

function formatShellCommand(cli, subcommand, targetPath) {
  const isWindows = process.platform === 'win32';
  const quotedCli = /\s/.test(cli) ? (isWindows ? `& ${quoteArg(cli)}` : quoteArg(cli)) : cli;
  return targetPath ? `${quotedCli} ${subcommand} ${quoteArg(targetPath)}` : `${quotedCli} ${subcommand}`;
}

function getOrCreateTerminal(cwd) {
  if (runTerminal && !runTerminal.exitStatus) {
    return runTerminal;
  }
  runTerminal = vscode.window.createTerminal({ name: 'KiranaLang', cwd });
  return runTerminal;
}

class KiranaCodeLensProvider {
  provideCodeLenses(document) {
    if (!vscode.workspace.getConfiguration('kirana').get('enableCodeLens', true)) {
      return [];
    }
    const topRange = new vscode.Range(0, 0, 0, 0);
    const lenses = [
      new vscode.CodeLens(topRange, { title: '▶ Run', command: 'kirana.runFile', tooltip: 'Run this .krn file' }),
      new vscode.CodeLens(topRange, { title: '🐞 Debug', command: 'kirana.debugFile', tooltip: 'Launch interactive KiranaLang debugger' }),
    ];
    const text = document.getText();
    if (text.includes('TestSuite') || text.includes('kirana.testing') || path.basename(document.fileName).startsWith('test_')) {
      lenses.push(new vscode.CodeLens(topRange, { title: '🧪 Run Tests', command: 'kirana.testFile', tooltip: 'Run with kirana test' }));
    }
    return lenses;
  }
}

async function startClient(context) {
  const cfg = vscode.workspace.getConfiguration('kirana');
  const lspPath = cfg.get('lspPath', 'kirana-lsp');

  const serverOptions = {
    run: { command: lspPath, transport: TransportKind.stdio },
    debug: { command: lspPath, transport: TransportKind.stdio },
  };

  const clientOptions = {
    documentSelector: [{ scheme: 'file', language: 'kirana' }],
  };

  client = new LanguageClient('kiranaLsp', 'KiranaLang Language Server', serverOptions, clientOptions);
  context.subscriptions.push({ dispose: () => { if (client) client.stop().catch(() => {}); } });
  try {
    await client.start();
  } catch (err) {
    vscode.window.showWarningMessage(
      `KiranaLang: Could not start '${lspPath}'. Install KiranaLang or set kirana.lspPath. (${err?.message || err})`
    );
  }
}

async function runWithCli(subcommand, useProjectEntry = false) {
  const editor = vscode.window.activeTextEditor;
  if (!editor && !useProjectEntry) {
    vscode.window.showWarningMessage('KiranaLang: Open a .krn file first.');
    return;
  }
  if (editor && editor.document.isUntitled && !useProjectEntry) {
    vscode.window.showWarningMessage('KiranaLang: Save the file before running.');
    return;
  }
  if (editor && editor.document.isDirty) {
    await editor.document.save();
  }
  const cwd = editor ? findProjectRoot(editor.document.fileName) : (vscode.workspace.workspaceFolders?.[0]?.uri.fsPath || process.cwd());
  const cli = vscode.workspace.getConfiguration('kirana').get('cliPath', 'kirana');
  const term = getOrCreateTerminal(cwd);
  term.show(true);
  const target = useProjectEntry ? null : editor.document.fileName;
  term.sendText(formatShellCommand(cli, subcommand, target));
}

function activate(context) {
  startClient(context);

  context.subscriptions.push(
    vscode.languages.registerCodeLensProvider({ language: 'kirana' }, new KiranaCodeLensProvider()),
    vscode.commands.registerCommand('kirana.runFile', () => runWithCli('run', false)),
    vscode.commands.registerCommand('kirana.runProject', () => runWithCli('run', true)),
    vscode.commands.registerCommand('kirana.testFile', () => runWithCli('test', false)),
    vscode.commands.registerCommand('kirana.debugFile', () => runWithCli('debug', false)),
    vscode.commands.registerCommand('kirana.formatFile', () => runWithCli('fmt', false)),
    vscode.commands.registerCommand('kirana.restartLsp', async () => {
      if (client) {
        await client.stop().catch(() => {});
        client = undefined;
      }
      await startClient(context);
      vscode.window.showInformationMessage('KiranaLang Language Server restarted.');
    })
  );
}

function deactivate() {
  return client ? client.stop() : undefined;
}

module.exports = { activate, deactivate };
