# 08. Web, Serverless HTTP & WASM Playground

## 1. Built-in HTTP Server (`kirana serve`)

Compile once, serve requests in microseconds with zero frameworks:

```python
# kirana: language=en
from kirana.http import req_method, req_path, respond_json

if req_path() == "/health":
    respond_json(200, {"status": "ok"})
else:
    respond_json(200, {"method": req_method(), "path": req_path()})
```

```powershell
kirana serve examples/12_web_serverless_http.krn --port 8080
```

## 2. Serverless / CGI (`kirana cgi`)

Zero persistent server — drop a `.krn` file behind Nginx/Apache/serverless runners:

```powershell
kirana cgi examples/12_web_serverless_http.krn
```

## 3. Robust HTTP Client (`kirana.http`)

Explicit timeout bounds (default 5000 ms, max 300 s), strict URL validation, and 4 MB bounded response reads:

```python
# kirana: language=en
from kirana.http import get
res = get("http://127.0.0.1:8080/health", 3000)
if res.get("ok"):
    print(res.get("body"))
```

## 4. Browser WebAssembly Playground

```powershell
zig build wasm
```
Open [playground/index.html](../playground/index.html) over any static HTTP server to compile and verify Kannada Unicode, Kanglish, and English code in-browser (131 KB WASM bundle).

See runnable example: [examples/12_web_serverless_http.krn](../examples/12_web_serverless_http.krn).
