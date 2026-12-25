total = 0
i = 0
while i < 5000:
    d = {"a": i, "b": i + 1, "c": i + 2}
    d["d"] = i + 3
    total = total + d["a"] + d["d"]
    d.pop("b")
    i = i + 1
print(total)
