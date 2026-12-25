import json

total = 0
i = 0
while i < 2000:
    raw = json.dumps({"id": i, "name": "kirana", "ok": True, "score": 42})
    obj = json.loads(raw)
    total = total + obj["id"] + obj["score"]
    i = i + 1
print(total)
