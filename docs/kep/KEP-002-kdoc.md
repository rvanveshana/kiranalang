# KEP-002: KDoc — The Official KiranaLang Docstring Standard

- **Status**: Accepted
- **Version**: 1.0
- **Tools**: `kiranadoc`, `kiranalint`, `kirana-lsp`

## 1. Design Philosophy
Unlike ecosystems fragmented across multiple docstring formats, KiranaLang defines **one single documentation syntax**: **`##` KDoc comments**.

- **Zero Runtime Overhead**: `##` doc-comments are stripped during compilation — **0 bytes** in VM bytecode, **0 bytes** in Native AOT `.exe` binaries, and **0.00% runtime CPU impact**.
- **Markdown-First**: Descriptions use standard GitHub-Flavored Markdown (inline `` `code` ``, lists, tables, links, fenced code blocks).
- **Tool-Native**: Parsed identically by `kiranadoc` (HTML/SEO API sites), `kiranalint` (parameter/signature validation), and `kirana-lsp` (hover tooltips).

## 2. Syntax
Place `##` lines directly above a module header, `class`, `def`, or top-level constant with no blank lines between the doc-comment and its declaration.

```python
## Computes a weighted photographic quality score.
##
## Penalizes severe highlight clipping and closed eyes to surface the
## sharpest frame in every burst cluster.
##
## @param sharpness: Laplacian sharpness score in `[0.0, 1.0]`.
## @param eyes_closed: `true` if AI face analysis detected a blink.
## @returns Composite score in `[0.0, 1.0]`.
## @raises ValueError: When `sharpness` is negative.
## @example
## ```kirana
## best = score_photo(0.88, false)
## ```
def score_photo(sharpness: float, eyes_closed: bool) -> float:
    ...
```

## 3. Official KDoc Tags
| Tag | Syntax | Purpose |
|---|---|---|
| `@param` | `@param name: Description` | Documents a function or method parameter (verified against signature by `kiranalint`). |
| `@returns` | `@returns Description` | Documents the return value. |
| `@raises` | `@raises ErrorType: Condition` | Documents exceptions thrown by this function. |
| `@deprecated` | `@deprecated Use new_fn() instead.` | Marks symbol deprecated in generated docs and IDE hints. |
| `@since` | `@since 0.2.0` | Records the version introducing this API. |
| `@example` | `@example` followed by fenced ` ```kirana ` block | Executable documentation snippet rendered with Copy button in `kiranadoc`. |

## 4. Module-Level Documentation
Place `##` lines immediately after the `# kirana: language=en` header at the top of a `.krn` file to describe the module's overview and usage.
