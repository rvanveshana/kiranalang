# KiranaLang for VS Code

Official VS Code extension for **KiranaLang** (`.krn`) — supporting **Kannada Unicode**, **Kanglish**, and **English** with:
- Instant TextMate syntax highlighting (`syntaxes/kirana.tmLanguage.json`)
- Live diagnostics, trilingual autocomplete, hover docs, and formatting powered by **`kirana-lsp`** (`zig build lsp`)
- One-click **Run Current File** (`kirana run`) and **Debug Current File** (`kirana debug`)

## Development & Packaging

```bash
# 1. Build the standalone Language Server from the repository root
zig build -Doptimize=ReleaseFast
zig build lsp -Doptimize=ReleaseFast

# 2. Install VS Code extension dependencies
cd editors/vscode
npm install

# 3. Press F5 in VS Code to launch Extension Development Host, or package:
npx @vscode/vsce package
```
