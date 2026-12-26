const vscode = require('vscode');
const { LanguageClient, TransportKind } = require('vscode-languageclient/node');

let client;
let runTerminal;

function quoteArg(value) {
  return `"${String(value).replace(/"/g, '\\"')}"`;
}

function formatShellCommand(cli, subcommand, filePath) {
  const isWindows = process.platform === 'win32';
  const quotedCli = /\s/.test(cli) ? (isWindows ? `& ${quoteArg(cli)}` : quoteArg(cli)) : cli;
  return `${quotedCli} ${subcommand} ${quoteArg(filePath)}`;
}

function getOrCreateTerminal(name) {
  if (runTerminal && !runTerminal.exitStatus) {
    return runTerminal;
  }
  runTerminal = vscode.window.createTerminal(name);
  return runTerminal;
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
      `KiranaLang: Could not start '${lspPath}'. Build it with 'zig build lsp' and set kirana.lspPath. (${err?.message || err})`
    );
  }
}

async function runWithCli(subcommand) {
  const editor = vscode.window.activeTextEditor;
  if (!editor) {
    vscode.window.showWarningMessage('KiranaLang: Open a .krn file first.');
    return;
  }
  if (editor.document.isUntitled) {
    vscode.window.showWarningMessage('KiranaLang: Save the file before running.');
    return;
  }
  if (editor.document.isDirty) {
    await editor.document.save();
  }
  const cli = vscode.workspace.getConfiguration('kirana').get('cliPath', 'kirana');
  const term = getOrCreateTerminal('KiranaLang');
  term.show();
  term.sendText(formatShellCommand(cli, subcommand, editor.document.fileName));
}

function activate(context) {
  startClient(context);

  context.subscriptions.push(
    vscode.commands.registerCommand('kirana.runFile', () => runWithCli('run')),
    vscode.commands.registerCommand('kirana.debugFile', () => runWithCli('debug')),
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
