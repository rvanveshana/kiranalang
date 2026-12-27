import json, sys, time

w = sys.argv[1]
if w == "cpu_loop":
    t0 = time.monotonic()
    total = 0
    for i in range(10000000):
        total += i % 7
    print(f"{total} {int((time.monotonic() - t0) * 1000)}")
elif w == "cpu_fib":
    def fib(n):
        return n if n <= 1 else fib(n - 1) + fib(n - 2)
    t0 = time.monotonic()
    res = fib(32)
    print(f"{res} {int((time.monotonic() - t0) * 1000)}")
elif w == "cpu_float":
    t0 = time.monotonic()
    acc = 1.0
    i = 0
    while i < 5000000:
        acc = acc + 0.0000015 * 2.0 - 0.000001
        i += 1
    check = 11 if 10.9 < acc < 11.1 else 0
    print(f"{check} {int((time.monotonic() - t0) * 1000)}")
elif w == "buffers_dot":
    a = [1.5] * 10000
    b = [2.0] * 10000
    t0 = time.monotonic()
    total = 0.0
    for _ in range(200):
        s = 0.0
        for x, y in zip(a, b):
            s += x * y
        total += s
    check = 6000000 if 5999999.0 < total < 6000001.0 else 0
    print(f"{check} {int((time.monotonic() - t0) * 1000)}")
elif w == "oop_dispatch":
    class Base:
        def __init__(self, v): self.v = v
        def compute(self): return self.v * 2
    class Child(Base):
        def compute(self): return super().compute() + 1
    t0 = time.monotonic()
    total = 0
    for i in range(100000):
        total += Child(i).compute()
    print(f"{total} {int((time.monotonic() - t0) * 1000)}")
elif w == "dict_churn":
    t0 = time.monotonic()
    d = {}
    for i in range(50000):
        d[i] = i * 3
    total = 0
    for i in range(50000):
        total += d[i]
    print(f"{total} {int((time.monotonic() - t0) * 1000)}")
elif w == "json_roundtrip":
    t0 = time.monotonic()
    total = 0
    for i in range(2000):
        raw = json.dumps({"id": i, "ok": True, "vals": [1, 2, 3, i]})
        obj = json.loads(raw)
        total += obj["id"]
    print(f"{total} {int((time.monotonic() - t0) * 1000)}")
