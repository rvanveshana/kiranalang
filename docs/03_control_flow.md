# 03. Control Flow (Conditions & Loops)

## Conditions (`if` / `elif` / `else`)

**English** | **Kanglish** (`adre`/`inadre`/`illa`) | **Kannada Unicode** (`ಆದರೆ`/`ಇಲ್ಲದಿದ್ದರೆ`/`ಇಲ್ಲ`)

```python
# kirana: language=en
if score >= 90:
    grade = "A"
elif score >= 75:
    grade = "B"
else:
    grade = "C"
```

```python
ಆದರೆ ಅಂಕ >= 90:
    ದರ್ಜೆ = "A"
ಇಲ್ಲದಿದ್ದರೆ ಅಂಕ >= 75:
    ದರ್ಜೆ = "B"
ಇಲ್ಲ:
    ದರ್ಜೆ = "C"
```

## Loops (`while`, `for`, `range`, `break`, `continue`, `pass`)

| English | Kanglish | Kannada Unicode |
| :--- | :--- | :--- |
| `while` / `for` / `in` | `vargu` / `prati` / `alli` | `ವರೆಗೆ` / `ಪ್ರತಿ` / `ಅಲ್ಲಿ` |
| `break` / `continue` / `pass` | `nillu` / `munde` / `bidu` | `ನಿಲ್ಲು` / `ಮುಂದೆ` / `ಬಿಡು` |
| `range(start, stop, step)` | `shreni(...)` | `ಶ್ರೇಣಿ(...)` |

```python
# kirana: language=en
total = 0
for i in range(1, 10, 1):
    if i == 2:
        continue
    if i == 6:
        break
    total = total + i
```

See runnable examples: [examples/03_conditions.krn](../examples/03_conditions.krn), [examples/04_loops.krn](../examples/04_loops.krn).
