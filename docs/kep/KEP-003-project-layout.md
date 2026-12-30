# KEP-003: Standard Kirana Project & Library Layout

- **Status**: Accepted
- **Version**: 1.0

## Tier 1 — CLI Tool / Small Utility
```text
my-tool/
├── kirana.json
├── src/
│   └── main.krn
├── tests/
│   └── main_test.krn
└── docs/
```

## Tier 2 — Desktop / Full-Stack Application
```text
my-studio/
├── kirana.json          # build.entry, paths.out, build.libDirs, build.subsystem
├── src/
│   ├── main.krn         # Thin bootstrap only
│   ├── config/          # Theme, i18n, constants
│   ├── models/          # Data schemas & KiranaDB models
│   ├── services/        # Business logic, workers, I/O
│   ├── stores/          # Reactive state stores
│   ├── components/      # Reusable UI widgets
│   └── views/           # Route-level pages & shell
├── assets/
├── tests/               # Dedicated *_test.krn suite (never *.spec)
├── docs/                # Markdown guides + kiranadoc.json
└── dist/                # Clean standalone release output (gitignored)
```

## Tier 3 — Native + Kirana Library Repository
Kirana packages are first-class citizens placed directly in **`lib/`** — never buried under `bindings/kirana/...`. External language wrappers (e.g., Python `pykiranaui`) live in their own dedicated repositories consuming the versioned C-ABI release.

```text
kiranaui/
├── kirana.json          # "lib": "lib"
├── kiranadoc.json       # Docs & versioned GitHub Pages config
├── build.zig            # Builds native C-ABI engine -> dist/lib/
├── src/                 # Native Zig engine implementation
├── include/             # Public C99 ABI header (.h)
├── lib/                 # First-class Kirana package (libDirs: ["../kiranaui/lib"])
│   ├── kiranaui.krn
│   └── kiranaui/
├── examples/
├── tests/
└── docs/
```
