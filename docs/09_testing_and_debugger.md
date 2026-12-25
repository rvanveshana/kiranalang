# 09. Unit Testing & Interactive Debugger

## Unit Testing (`kirana.testing` & `kirana test`)

```python
# kirana: language=en
from kirana.testing import TestSuite, assert_eq, assert_raises
from kirana.math import gcd

suite = TestSuite("MySuite")
suite.test("gcd", fn() => assert_eq(gcd(54, 24), 6))
suite.finish()
```

Supports `before_each(hook)`, `after_each(hook)`, `assert_eq`, `assert_ne`, `assert_true`, `assert_false`, `assert_contains`, and `assert_raises`.

```powershell
kirana test tests/language/test_all_features.krn
```

## Interactive Debugger (`kirana debug`)

```powershell
kirana debug examples/11_async_and_channels.krn --break 10
```

Commands: `b <line>` (breakpoint), `s` (step into), `n` (step over), `o` (step out), `c` (continue), `p` (stack + locals), `bt` (backtrace), `l` (source listing), `q` (quit).

See runnable example: [examples/13_unit_testing.krn](../examples/13_unit_testing.krn).
