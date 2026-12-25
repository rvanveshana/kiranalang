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

## JS-Like `async`/`await` & Channels

Calling an `async` function immediately returns a concurrent task handle:

```python
# kirana: language=en
async def fetch(id: int):
    sleep(1)
    return id * 10

t1 = fetch(3)
t2 = fetch(4)
print(await t1 + await t2)  # 70
```

Same in Kannada Unicode:
```python
ಅಸಮ ಕ್ರಿಯೆ ತರು(id: ಸಂಖ್ಯೆ):
    ಮಲಗು(1)
    ಕೊಡು id * 10

ಮುದ್ರಿಸು(ಕಾಯು ತರು(3) + ಕಾಯು ತರು(4))
```

See runnable examples: [examples/05_functions_and_closures.krn](../examples/05_functions_and_closures.krn), [examples/11_async_and_channels.krn](../examples/11_async_and_channels.krn).
