// Modular KiranaLang VS Code Debugger & PyCharm-style Inline Values Provider.
// Inline values execute ONLY while paused at a breakpoint/step (zero runtime overhead).

const path = require('path');
const vscode = require('vscode');

const KIRANA_KEYWORDS = new Set([
  // English
  'def', 'fn', 'class', 'public', 'private', 'protected', 'internal',
  'if', 'elif', 'else', 'for', 'in', 'while', 'break', 'continue', 'pass',
  'return', 'yield', 'try', 'except', 'finally', 'raise', 'with', 'as',
  'import', 'from', 'and', 'or', 'not', 'is', 'global', 'async', 'await',
  'true', 'false', 'none', 'enum', 'match', 'case', 'assert', 'print',
  'int', 'float', 'str', 'string', 'bool', 'list', 'tuple', 'set', 'dict',
  'range', 'type', 'sleep', 'len',
  // Kanglish
  'kriya', 'roopa', 'saarva', 'swanta', 'vansha', 'olage', 'adre', 'inadre',
  'illa', 'prati', 'alli', 'vargu', 'nillu', 'munde', 'bidu', 'kodu', 'taru',
  'nodu', 'tappu', 'kone', 'yese', 'jote', 'aagi', 'tago', 'inda', 'mattu',
  'athva', 'alla', 'ide', 'ella', 'asama', 'kaayu', 'houdu', 'sullu', 'shunya',
  'mudrisu', 'vidha', 'malagu', 'shreni',
]);

/**
 * Strips comments and string literals from a source line while preserving
 * exact character column offsets so InlineValue ranges align accurately.
 */
function maskStringsAndComments(line) {
  let out = '';
  let quote = null;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (quote) {
      if (ch === '\\' && i + 1 < line.length) {
        out += '  ';
        i++;
      } else if (ch === quote) {
        quote = null;
        out += ' ';
      } else {
        out += ' ';
      }
    } else if (ch === '#') {
      return out;
    } else if (ch === '"' || ch === "'") {
      quote = ch;
      out += ' ';
    } else {
      out += ch;
    }
  }
  return out;
}

class KiranaInlineValuesProvider {
  provideInlineValues(document, viewPort, context) {
    const values = [];
    const stoppedLine = context.stoppedLocation ? context.stoppedLocation.end.line : viewPort.end.line;
    const startLine = Math.max(0, viewPort.start.line);
    const endLine = Math.min(document.lineCount - 1, stoppedLine);

    // Match Latin & Kannada Unicode identifiers
    const identRegex = /(?<![.\w\u0C80-\u0CFF])([A-Za-z_\u0C80-\u0CFF][A-Za-z0-9_\u0C80-\u0CFF]*)/g;

    for (let lineNo = startLine; lineNo <= endLine; lineNo++) {
      const rawLine = document.lineAt(lineNo).text;
      const trimmed = rawLine.trim();
      if (!trimmed || trimmed.startsWith('#') || trimmed.startsWith('import ') || trimmed.startsWith('from ')) {
        continue;
      }
      if (/^(def|fn|class|kriya|roopa|ಕ್ರಿಯೆ|ರೂಪ)\b/.test(trimmed)) {
        // Still allow parameter names inside `def foo(a, b):` if paused inside the function
        const parenOpen = rawLine.indexOf('(');
        const parenClose = rawLine.lastIndexOf(')');
        if (parenOpen >= 0 && parenClose > parenOpen) {
          const paramsSlice = rawLine.slice(parenOpen + 1, parenClose);
          const paramRe = /\b([A-Za-z_\u0C80-\u0CFF][A-Za-z0-9_\u0C80-\u0CFF]*)\b/g;
          let m;
          const seen = new Set();
          while ((m = paramRe.exec(paramsSlice)) !== null) {
            const name = m[1];
            const after = paramsSlice.slice(m.index + name.length).trimStart();
            // Skip type annotation names (after `:`)
            const before = paramsSlice.slice(0, m.index).trimEnd();
            if (before.endsWith(':') || KIRANA_KEYWORDS.has(name) || seen.has(name)) continue;
            seen.add(name);
            const col = parenOpen + 1 + m.index;
            values.push(new vscode.InlineValueVariableLookup(
              new vscode.Range(lineNo, col, lineNo, col + name.length),
              name,
              false
            ));
          }
        }
        continue;
      }

      const masked = maskStringsAndComments(rawLine);
      const seenOnLine = new Set();
      let match;
      while ((match = identRegex.exec(masked)) !== null) {
        const name = match[1];
        if (KIRANA_KEYWORDS.has(name) || seenOnLine.has(name)) continue;
        // Skip direct function call targets `foo(...)` so only data variables display inline
        const after = masked.slice(match.index + name.length).trimStart();
        if (after.startsWith('(')) continue;
        // Skip type annotations `x: int`
        const before = masked.slice(0, match.index).trimEnd();
        if (before.endsWith(':')) continue;

        seenOnLine.add(name);
        const range = new vscode.Range(lineNo, match.index, lineNo, match.index + name.length);
        values.push(new vscode.InlineValueVariableLookup(range, name, false));
      }
    }
    return values;
  }
}

function registerDebugger(context, getCliPath) {
  context.subscriptions.push(
    vscode.languages.registerInlineValuesProvider({ language: 'kirana' }, new KiranaInlineValuesProvider()),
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
    })
  );
}

module.exports = { registerDebugger, KiranaInlineValuesProvider };
