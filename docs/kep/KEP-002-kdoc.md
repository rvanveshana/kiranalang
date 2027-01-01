# KEP-002: KDoc — The Official KiranaLang Docstring Standard

- **Status**: Accepted
- **Version**: 1.1
- **Tools**: `kiranadoc`, `kiranalint`, `kirana-lsp`

## 1. Design Philosophy

KiranaLang defines **one single documentation syntax**: **`##` KDoc comments**.

- **Zero Runtime Overhead**: `##` doc-comments are stripped during lexing — **0 bytes** in VM bytecode, **0 bytes** in Native AOT executables, **0 bytes** in `--embedded` firmware, and **0.00% runtime CPU impact**.
- **Markdown-First**: Prose uses standard GitHub-Flavored Markdown (inline `` `code` ``, lists, tables, links, fenced code blocks).
- **Tool-Native**: Parsed identically by `kiranadoc` (versioned HTML/Markdown API sites), `kiranalint --kdoc` (parameter/signature validation), and `kirana-lsp` (IDE hover tooltips).

---

## 2. Syntax

Place `##` lines directly above a module header, `class`, `def`, or top-level constant with no blank lines between the doc-comment and its declaration.

```kirana
## Computes a weighted photographic quality score.
##
## Penalizes severe highlight clipping and closed eyes to surface the
## sharpest frame in every burst cluster.
##
## @param sharpness: Laplacian sharpness score in `[0.0, 1.0]`.
## @param eyes_closed: `true` if face analysis detected a blink.
## @returns Composite score in `[0.0, 1.0]`.
## @raises ValueError: When `sharpness` is outside `[0.0, 1.0]`.
## @note Pure deterministic calculation — safe to call from concurrent `async` tasks.
## @warning Scores from different camera sensors are not directly comparable without calibration.
## @see kirana.buffers.dot
## @example Sharp open-eye frame
## ```kirana
## best = score_photo(0.88, false)
## print(best)
## ```
## @example Handling invalid input
## ```kirana
## try:
##     score_photo(-0.1, false)
## except err:
##     print("Rejected:", err)
## ```
def score_photo(sharpness: float, eyes_closed: bool) -> float:
    ...
```

---

## 3. Official KDoc Tags

| Tag | Syntax | Repeatable | Purpose |
| :--- | :--- | :---: | :--- |
| `@param` | `@param name: Description` | Yes | Documents a function or method parameter (verified against the signature by `kiranalint --kdoc`). |
| `@returns` | `@returns Description` | No | Documents the return value and its contract. |
| `@raises` | `@raises ErrorType: Condition` | Yes | Documents exceptions thrown by this function or method. |
| `@note` | `@note Additional context` | Yes | Highlights non-obvious behavior, complexity guarantees, or runtime semantics (rendered as an info callout in `kiranadoc`). |
| `@warning` | `@warning Sharp edge or risk` | Yes | Flags lifetime rules, destructive actions, thread-safety caveats, or platform limits (rendered as a warning callout in `kiranadoc`). |
| `@see` | `@see module.symbol` or URL | Yes | Cross-references related functions, classes, modules, or external guides. |
| `@deprecated` | `@deprecated Use new_fn() instead.` | No | Marks a symbol deprecated in generated docs and `kirana-lsp` hints. |
| `@since` | `@since 0.6.0` | No | Records the version that introduced this API. |
| `@example` | `@example [Scenario Title]` followed by a fenced ` ```kirana ` block | Yes | Self-contained runnable snippet rendered with a title and Copy button in `kiranadoc`. |

---

## 4. Named `@example <Scenario>` Blocks

A bare `@example` is valid when a symbol needs only one short snippet. When a function supports multiple modes, optional arguments, or important failure paths, give each `@example` block a concise scenario title on the same line:

```kirana
## Sends an HTTP `GET` request to `url`.
## @param url: Target HTTP or HTTPS URL.
## @param opts: Optional kwargs (`params`, `headers`, `bearer`, `timeout`).
## @returns HTTP `Response` object.
## @note Automatically decompresses `gzip` and `deflate` response bodies.
## @warning Unavailable in the browser WASM playground (raises `IoError`).
## @see kirana.http.Session
## @example Basic JSON fetch
## ```kirana
## from kirana.http import get
## res = get("https://api.example.com/status").raise_for_status()
## print(res.json())
## ```
## @example With query params and bearer token
## ```kirana
## from kirana.http import get
## res = get(
##     "https://api.example.com/tasks",
##     params={"done": "false"},
##     bearer="tok_live_123",
##     timeout=3000
## )
## print(res.status)
## ```
def get(url: str, **opts) -> Response:
    ...
```

### Multi-Scenario Best Practices

1. **Lead with the common happy path**: Make the first `@example` the 3–6 line call 80% of callers need (`@example Basic usage`).
2. **Add a second scenario only when it teaches something distinct**: Good follow-up scenarios cover optional kwargs, error recovery (`try ... except`), resource cleanup (`with`), or edge cases (`none` / empty inputs). Avoid duplicating trivial variations.
3. **Keep every example self-contained**: Include the exact `from kirana.<mod> import ...` statement and valid KiranaLang syntax (`true`, `false`, `none`, `.length()`) so readers can copy-paste directly into a `.krn` file or the WASM playground.
4. **Keep scenario titles short and concrete**: Prefer `@example Atomic write with cleanup` or `@example Handling JsonError` over vague titles like `@example Advanced`.
5. **Pair `@warning` with the safe pattern**: Whenever you document a sharp edge (such as `kirana.ffi` pointer lifetimes or `kirana.files` overwrite modes), follow up with an `@example` showing the safe `with` or `try ... finally` idiom.

---

## 5. Module-Level Documentation

Place `##` lines immediately after the `# kirana: language=en` header at the top of a `.krn` file to describe the module's purpose, key types, and high-level usage:

```kirana
# kirana: language=en
## kirana.json — Strict RFC 8259 JSON Serialization & Deserialization.
##
## @note Decoding uses a single-pass streaming scanner in Native AOT builds.
## @see kirana.files
```

For trilingual modules (`# kirana: language=kn` or `# kirana: language=knu`), prose inside `##` comments may be written in English, Kannada, or both, while keeping tag names (`@param`, `@returns`, `@raises`, `@note`, `@warning`, `@see`, `@example`) in ASCII so `kiranadoc`, `kiranalint`, and `kirana-lsp` parse them uniformly.
