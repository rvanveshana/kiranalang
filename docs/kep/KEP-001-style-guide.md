# KEP-001: KiranaLang Code Style & Engineering Standard

- **Status**: Accepted
- **Version**: 1.0
- **Applies To**: KiranaLang Core, Official Libraries, and Applications

## 1. File Header & Encoding
- Always encode `.krn` files in UTF-8 with LF line endings.
- Begin every file with a language directive (`# kirana: language=en`, `kn`, or `knu`).
- Keep source files modular: **<= 450 lines** in applications and libraries (**<= 800 lines** in compiler core).

## 2. Indentation & Whitespace
- Use **4 spaces** per indentation level (never tabs).
- Target a maximum line length of **120 characters**.
- Surround binary operators (`=`, `+=`, `==`, `!=`, `<`, `>`, `+`, `-`) with a single space; keep compound operators (`+=`, `-=`, `*=`, `/=`) unbroken.

## 3. Naming Conventions
| Construct | Convention | Example |
|---|---|---|
| Modules / Files | `snake_case.krn` | `lazy_media_service.krn` |
| Functions / Methods | `snake_case` | `score_photo()` |
| Variables / Parameters | `snake_case` | `thumb_cache` |
| Classes | `PascalCase` | `StudioStore`, `ModalDialog` |
| Constants | `UPPER_SNAKE_CASE` | `MAX_RETRY_COUNT` |
| Private Class Members | `_leading_underscore` | `self._cache` (enforced by compiler) |

## 4. Imports & Standard Library Hygiene
1. Standard library imports (`kirana.path`, `kirana.regex`, `kirana.json`, `kirana.tasks`).
2. Third-party / ecosystem libraries (`kiranaui`, `kiranadb`, `kiranaimg`).
3. Local project imports (`models.*`, `services.*`, `stores.*`, `views.*`).
- **Never** call internal `__kirana_*` runtime intrinsics in application code — always import the public stdlib wrapper (`kirana.path`, `kirana.files`, `kirana.ffi`, `kirana.buffers`).

## 5. Correctness & Safety Rules (Enforced by `kiranalint`)
- **No Loop-Closure Traps**: Never register a `lambda` directly inside a `for`/`while` loop that captures the mutable loop variable; extract a factory helper function (`_make_item_btn(app, item)`).
- **No Silent Swallowed Exceptions**: Avoid bare `except: pass` unless intentionally ignoring non-critical cleanup. Surface errors to callers or UI error boundaries.
- **No Shadowing Built-ins**: Never assign to built-in names (`int`, `str`, `list`, `dict`, `len`, `type`, `range`).
- **No Unused Imports or Variables**: Remove dead code cleanly.
