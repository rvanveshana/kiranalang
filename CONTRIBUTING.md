# Contributing to KiranaLang

Thank you for your interest in contributing to **KiranaLang** (`kirana`).

## Quick Start for Contributors

1. Fork and clone the repository:
   ```powershell
   git clone https://github.com/YOUR_USERNAME/kiranalang.git
   cd kiranalang
   ```
2. Install **Zig `0.17.x`** from [ziglang.org/download](https://ziglang.org/download/).
3. Build all targets and run the full verification suite:
   ```powershell
   zig build
   zig build lsp
   zig build wasm
   zig build test
   ./tools/test_cli.ps1
   ./tools/test_examples.ps1
   ```

## Repository Structure

- `config/constants.zig` — Language profiles, keywords, host builtins, and runtime limits.
- `src/` — Lexer, parser, AST, semantic analyzer, compiler, optimizer, bytecode verifier, VM, GC, concurrency scheduler, CLI, debugger, formatter, AOT Zig backend, WASM playground, and `kirana-lsp`.
- `lib/kirana/` — Standard library modules (`math`, `collections`, `json`, `files`, `time`, `tasks`, `testing`, `http`).
- `editors/vscode/` — Official VS Code extension and TextMate grammar.
- `examples/` — 24 runnable `.krn` examples with `.out` expected-output snapshots.
- `tests/` — Zig unit/integration tests and KiranaLang-native `.krn` test suites.
- `website/src/content/docs/` — Single source of truth for all user documentation (Astro Starlight).

## Pull Request Guidelines

- Keep changes focused, minimal, and covered by tests (Zig unit/integration tests and/or `.krn` examples with `.out` snapshots).
- When adding or changing language keywords, built-in methods, CLI options, or stdlib APIs, update:
  1. `src/lsp_main.zig` (LSP completions & hover)
  2. `editors/vscode/syntaxes/kirana.tmLanguage.json` (syntax highlighting)
  3. `website/src/content/docs/` (user documentation)
- Ensure all checks pass before opening a PR: `zig build`, `zig build lsp`, `zig build wasm`, `zig build test`, `./tools/test_cli.ps1`, and `./tools/test_examples.ps1`.

## Community

- Issues & feature requests: [GitHub Issues](https://github.com/rvanveshana/kiranalang/issues)
- Security disclosures: see [SECURITY.md](SECURITY.md)
- Community standards: see [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
