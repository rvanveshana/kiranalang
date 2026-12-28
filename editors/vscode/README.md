# KiranaLang for VS Code

Official **KiranaLang** (`.krn`) extension for **Desktop VS Code** and **VS Code for the Web** (`vscode.dev` / `github.dev`), supporting **English (`en`)**, **Kanglish (`kn`)**, and **Kannada Unicode (`knu`)** profiles.

- **Official Documentation**: [https://rvanveshana.github.io/kiranalang/](https://rvanveshana.github.io/kiranalang/)
- **Live Browser Playground (WASM)**: [https://rvanveshana.github.io/kiranalang/playground/](https://rvanveshana.github.io/kiranalang/playground/)
- **Source & Releases**: [https://github.com/rvanveshana/kiranalang](https://github.com/rvanveshana/kiranalang)
- **Sponsor**: [RV Anveshana — https://rvanveshana.com/](https://rvanveshana.com/)

---

## Features

- **Native Line-by-Line Graphical Debugger (DAP)**:
  - Click in the editor gutter to set red-dot breakpoints on any `.krn` line and press **`F5`** (or click **`🐞 Debug`**).
  - Full VS Code debugging toolbar: **Continue (`F5`)**, **Step Over (`F10`)**, **Step Into (`F11`)**, **Step Out (`Shift+F11`)**, **Restart**, and **Stop (`Shift+F5`)**.
  - Live **Variables** panel with real local variable names and types, **Call Stack** navigation, **Hover** value inspection, and live streaming **Debug Console** output.
- **Direct Process Runner (No Shell / Python `.venv` Conflicts)**:
  - One-click **▶ Run** (`Ctrl+Alt+R` / `Cmd+Alt+R`), **🧪 Run Tests**, **Run Project (`kirana.json`)**, and **Check** directly via VS Code `ProcessExecution` tasks.
- **Syntax-Aware Formatter (`Shift+Alt+F` & Format on Save)**:
  - Normalizes 4-space indentation, parentheses/colon/comma/operator spacing, and inline comments while preserving strings and multiline literals verbatim.
- **Profile-Isolated Autocomplete, Hover & Multi-File LSP**:
  - Suggestions strictly follow the active language profile (`# kirana: language=en|kn|knu`) with zero cross-profile mixing.
  - Covers keywords, built-in conversions (`int`, `float`, `str`, `bool`, `list`, `tuple`, `set`, `range`), collection/string methods, all 12 `kirana.*` standard library modules, Go to Definition (`F12`), Find References (`Shift+F12`), Outline, and live diagnostics.
- **Built-In Toolchain Manager (Auto-Detection, Per-Project Versions, Install & Update)**:
  - Automatically detects KiranaLang from `kirana.json` (`"kiranaVersion"`), `kirana.cliPath`, `PATH`, or your local user install (`%LOCALAPPDATA%\kirana` on Windows, `~/.local/kirana` on Linux/macOS).
  - Click the version badge in the status bar to switch versions per project, install any release tag, or update to the latest release in one click.
- **Custom `.krn` File Icon & Status Bar Controls**:
  - Dedicated KiranaLang sun-ray SVG icon for `.krn` files, inline CodeLens (`▶ Run | 🐞 Debug | ✨ Format | 🧪 Run Tests`), and one-click profile switcher (`en` / `kn` / `knu`).
- **VS Code for the Web (`vscode.dev`)**:
  - Runs KiranaLang directly in the browser via WebAssembly with zero local installation.

---

## Quick Start

1. Install this extension from the VS Code Marketplace (or install `kiranalang-vscode.vsix` from [GitHub Releases](https://github.com/rvanveshana/kiranalang/releases)).
2. Install KiranaLang CLI (or click **Install Latest KiranaLang** when prompted inside VS Code):
   - **Windows (PowerShell)**: `irm https://rvanveshana.github.io/kiranalang/install.ps1 | iex`
   - **Linux / macOS**: `curl -fsSL https://rvanveshana.github.io/kiranalang/install.sh | sh`
3. Open any `.krn` file and press **`Ctrl+Alt+R`** to run, **`F5`** to debug, or **`Shift+Alt+F`** to format.

---

## Commands & Shortcuts

| Command | Shortcut | Description |
| :--- | :---: | :--- |
| `KiranaLang: Run Current File` | `Ctrl+Alt+R` / `Cmd+Alt+R` | Run the active `.krn` file |
| `KiranaLang: Debug Current File` | `F5` | Launch native line-by-line debugger (DAP) |
| `KiranaLang: Format Current File` | `Shift+Alt+F` | Format the active `.krn` file in place |
| `KiranaLang: Run Test File` | — | Run the active `.krn` test suite (`kirana test`) |
| `KiranaLang: Run Project Entry (kirana.json)` | — | Run the project entry defined in `kirana.json` |
| `KiranaLang: Switch Language Profile (en / kn / knu)` | Status bar | Switch `# kirana: language=...` header |
| `KiranaLang: Select / Manage Version for Project` | Status bar | Switch, install, or update KiranaLang versions |

---

## Extension Settings

| Setting | Default | Description |
| :--- | :--- | :--- |
| `kirana.cliPath` | `kirana` | Executable name on `PATH` or full path to a `kirana` binary |
| `kirana.lspPath` | `kirana-lsp` | Executable name on `PATH` or full path to `kirana-lsp` |
| `kirana.enableCodeLens` | `true` | Show inline Run / Debug / Format / Test CodeLens actions |
| `kirana.wasmUrl` | Official WASM URL | WebAssembly runtime URL used in VS Code for the Web |

---

## Author & Sponsor

Created by **Ravikirana Byadarahalli** · Sponsored by **[RV Anveshana](https://rvanveshana.com/)**  
Licensed under the [MIT License](LICENSE).
