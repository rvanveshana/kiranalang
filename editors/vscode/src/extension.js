const vscode = require('vscode');
const { LanguageClient, TransportKind } = require('vscode-languageclient/node');

let client;

function activate(context) {
  const cfg = vscode.workspace.getConfiguration('kirana');
  const lspPath = cfg.get('lspPath', 'kirana-lsp');

  const serverOptions = {
    run: { command: lspPath, transport: TransportKind.stdio },
    debug: { command: lspPath, transport: TransportKind.stdio },
  };

  const clientOptions = {
    documentSelector: [{ scheme: 'file', language: 'kirana' }],
  };

  try {
    client = new LanguageClient('kiranaLsp', 'KiranaLang Language Server', serverOptions, clientOptions);
    client.start().catch(() => {
      vscode.window.showWarningMessage(
        `KiranaLang: Could not start '${lspPath}'. Build it with 'zig build lsp' and set kirana.lspPath.`
      );
    });
  } catch (_) {}

  context.subscriptions.push(
    vscode.commands.registerCommand('kirana.runFile', () => {
      const editor = vscode.window.activeTextEditor;
      if (!editor) return;
      const cli = vscode.workspace.getConfiguration('kirana').get('cliPath', 'kirana');
      const term = vscode.window.createTerminal('KiranaLang Run');
      term.show();
      term.sendText(`${cli} run "${editor.document.fileName}"`);
    }),
    vscode.commands.registerCommand('kirana.debugFile', () => {
      const editor = vscode.window.activeTextEditor;
      if (!editor) return;
      const cli = vscode.workspace.getConfiguration('kirana').get('cliPath', 'kirana');
      const term = vscode.window.createTerminal('KiranaLang Debug');
      term.show();
      term.sendText(`${cli} debug "${editor.document.fileName}"`);
    })
  );
}

function deactivate() {
  return client ? client.stop() : undefined;
}

module.exports = { activate, deactivate };
