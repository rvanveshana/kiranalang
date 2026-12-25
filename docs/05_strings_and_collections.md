# 05. Strings & Collections

## Collection Literals & Slicing
- **List**: `[1, 2, 3]` (supports multiline inside `[]`, slicing `nums[1:3]`)
- **Tuple**: `(1, 2, 3)`
- **Set**: `{1, 2, 3}`
- **Dict**: `{"key": "value"}`

## Built-In Methods (English & Kanglish Parity)

| Type | English | Kanglish | Behavior |
| :--- | :--- | :--- | :--- |
| **String** | `lower()`, `upper()`, `strip()` | `chikku()`, `doddu()`, `kadi()` | Case & whitespace |
| **String** | `find(sub)`, `replace(a, b)` | `huduk(sub)`, `badla(a, b)` | Search & replace |
| **String** | `split(sep)`, `join(list)` | `ode(sep)`, `jote(list)` | Split & join |
| **List** | `append(x)`, `insert(i, x)`, `remove(x)` | `serisu(x)`, `haku(i, x)`, `tegi(x)` | Add & remove |
| **List** | `pop()`, `sort()`, `reverse()`, `clear()` | `kithu()`, `jodisu()`, `ultha()`, `khaali()` | Order & clear |
| **Seq** | `length()`, `count()`, `contains(x)` | `gatra()`, `enisu()`, `olagide(x)` | Size & membership |
| **Dict** | `get(k)`, `update(k, v)`, `pop(k)` | `tago(k)`, `badala(k, v)`, `kithu(k)` | Read & mutate |
| **Dict** | `keys()`, `values()`, `items()` | `kili()`, `bele()`, `jodi()` | Views |
| **Set** | `union(s)`, `intersection(s)`, `difference(s)` | `koodu(s)`, `ondu(s)`, `bere(s)` | Set algebra |

See runnable examples: [examples/06_strings.krn](../examples/06_strings.krn), [examples/07_collections.krn](../examples/07_collections.krn).
