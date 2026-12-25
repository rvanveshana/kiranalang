# 07. Modules & Standard Library (`lib/kirana/`)

Import syntax (identical across English `from`/`import`, Kanglish `inda`/`tago`, Kannada Unicode `ಇಂದ`/`ತಗೋ`):

```python
from kirana.math import gcd, clamp
import kirana.time
```

## Minimal DRY Standard Library

| Module | Exports | Purpose |
| :--- | :--- | :--- |
| **`kirana.math`** | `abs`, `minimum`, `maximum`, `clamp`, `gcd`, `pow_int` | Checked 48-bit math |
| **`kirana.collections`** | `sum`, `sum_from`, `all`, `any` | Collection reductions |
| **`kirana.json`** | `encode`, `decode` | Strict JSON |
| **`kirana.files`** | `read_text`, `write_text`, `path_join`, `basename`, `dirname` | UTF-8 files & paths |
| **`kirana.time`** | `monotonic_ms`, `wall_ms`, `sleep_ms` | Timestamps & sleep |
| **`kirana.tasks`** | `cancel`, `done`, `wait_for`, `channel`, `send`, `receive`, `close` | Tasks & bounded channels |
| **`kirana.testing`** | `TestSuite`, `assert_eq`, `assert_ne`, `assert_true`, `assert_false`, `assert_contains`, `assert_raises` | Unit testing framework |
| **`kirana.http`** | `request`, `get`, `post`, `put`, `delete`, `req_method`, `req_path`, `req_body`, `respond`, `respond_json` | Robust HTTP client & serverless web |

See runnable example: [examples/10_modules_and_stdlib.krn](../examples/10_modules_and_stdlib.krn).
