# 04. Functions, Closures & JS-Like `async`/`await`

## Functions, Defaults, Variadics & Lambdas

| English | Kanglish | Kannada Unicode |
| :--- | :--- | :--- |
| `def` / `fn` / `function` | `kriya` | `ಕ್ರಿಯೆ` |
| `return` | `kodu` | `ಕೊಡು` |
| `async` / `await` | `asama` / `kaayu` | `ಅಸಮ` / `ಕಾಯು` |

```python
# kirana: language=en
def scale(x: int, factor: int = 3):
    return x * factor

def sum_all(first: int, *rest):
    total = first
    for v in rest:
        total = total + v
    return total

def make_adder(base: int):
    return fn(x: int) => base + x
```

## Colorless Caller-Side `async`/`await` (No Function Coloring!)

Every function is a normal function — synchronous by default, with non-blocking timers & I/O behind the scenes. The **caller** decides when to run any function concurrently:

```python
# kirana: language=en
def fetch(id: int):
    sleep(1)
    return id * 10

# Synchronous call:
one = fetch(1)

# Caller-side concurrent calls (no `async def` needed!):
t1 = async fetch(3)
t2 = async fetch(4)
print(await t1 + await t2)  # 70
```

Same in Kannada Unicode:
```python
ಕ್ರಿಯೆ ತರು(id: ಸಂಖ್ಯೆ):
    ಮಲಗು(1)
    ಕೊಡು id * 10

ಮುದ್ರಿಸು(ಕಾಯು ಅಸಮ ತರು(3) + ಕಾಯು ಅಸಮ ತರು(4))
```

See runnable examples: [examples/05_functions_and_closures.krn](../examples/05_functions_and_closures.krn), [examples/11_async_and_channels.krn](../examples/11_async_and_channels.krn).
