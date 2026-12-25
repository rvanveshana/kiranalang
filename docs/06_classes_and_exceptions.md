# 06. Classes, Visibility & Exceptions

## Classes, Inheritance & Visibility

Keywords: `class`/`roopa`/`ರೂಪ`, `public`/`saarva`/`ಸಾರ್ವ`, `protected`/`vansha`/`ವಂಶ`, `private`/`swanta`/`ಸ್ವಂತ`, `internal`/`olage`/`ಒಳಗೆ`.

```python
# kirana: language=en
class Vehicle:
    public def init(name: string):
        tanna.name = name
    protected def base_speed():
        return 60
    public def top_speed():
        return tanna.base_speed()

class BulletTrain(Vehicle):
    public def top_speed():
        return super.top_speed() + 240
```

## Nested Exceptions (`try` / `except` / `finally` / `raise`)

Keywords: `try`/`nodu`/`ನೋಡು`, `except`/`tappu`/`ತಪ್ಪು`, `finally`/`kone`/`ಕೊನೆ`, `raise`/`yese`/`ಎಸೆ`, `as`/`aagi`/`ಆಗಿ`.

```python
# kirana: language=en
try:
    x = 1 / 0
except ZeroDivisionError as e:
    print("handled division by zero")
finally:
    print("cleanup always executes")
```

See runnable examples: [examples/08_classes_and_oop.krn](../examples/08_classes_and_oop.krn), [examples/09_exceptions.krn](../examples/09_exceptions.krn).
