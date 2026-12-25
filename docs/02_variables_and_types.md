# 02. Variables, Types & Operators

KiranaLang supports gradual typing with zero-overhead NaN-boxed 64-bit values.

## Data Types

| Type | English | Kanglish | Kannada Unicode | Examples |
| :--- | :--- | :--- | :--- | :--- |
| Integer (48-bit signed) | `int` | `sankhye` | `ಸಂಖ್ಯೆ` | `42`, `1_000_000`, `-7` |
| Float (IEEE 754) | `float` | `dashamsha` | `ದಶಾಂಶ` | `3.14`, `0.5` |
| Boolean | `bool` | `tarka` | `ತರ್ಕ` | `true`/`false`, `houdu`/`sullu`, `ಸರಿ`/`ಸುಳ್ಳು` |
| String (UTF-8) | `string` / `str` | `padya` | `ಪಠ್ಯ` | `"hi"`, `r'C:\a'`, `f"Hi {x}"` |
| None | `none` | `shunya` | `ಶೂನ್ಯ` | `none`, `shunya`, `ಶೂನ್ಯ` |

## Example

```python
# kirana: language=en
count: int = 1_000
price: float = 19.5
active: bool = true
print(f"Total: {count} @ {price}")
```

## Operators
- **Arithmetic**: `+`, `-`, `*`, `/`, `%` (checked 48-bit integer overflow & division-by-zero)
- **Comparison**: `==`, `!=`, `<`, `<=`, `>`, `>=`, `in`/`alli`/`ಅಲ್ಲಿ`, `is`/`ide`/`ಇದೆ`
- **Logical**: `and`/`mattu`/`ಮತ್ತು`, `or`/`athva`/`ಅಥವಾ`, `not`/`alla`/`ಅಲ್ಲ`

See runnable example: [examples/02_variables_and_types.krn](../examples/02_variables_and_types.krn).
