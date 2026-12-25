# 01. Quickstart & CLI

Install official **Zig `0.17.x`** ([ziglang.org/download](https://ziglang.org/download/)) and build a single ~1.4 MB executable:

```powershell
zig build -Doptimize=ReleaseFast
```

## Hello World (All 3 Profiles)

**Kannada Unicode** (default):
```python
ಮುದ್ರಿಸು("ನಮಸ್ಕಾರ ಕಿರಣ!")
```

**Kanglish** (default):
```python
mudrisu("Namaskara Kirana!")
```

**English** (`# kirana: language=en` on line 1):
```python
# kirana: language=en
print("Hello, KiranaLang!")
```

## CLI Commands

| Command | Purpose |
| :--- | :--- |
| `kirana run <file.krn>` | Compile & run a program |
| `kirana test <file.krn>` | Run a `kirana.testing` test suite |
| `kirana debug <file.krn> [--break LINE]` | Interactive source-level debugger |
| `kirana serve <file.krn> [--port 8080]` | Built-in HTTP/1.1 server (compiles once) |
| `kirana cgi <file.krn>` | Serverless CGI HTTP handler |
| `kirana check <file.krn>` | Type-check, compile & verify bytecode |
| `kirana fmt <file.krn>` | Format source file in place |

See runnable example: [examples/01_hello_world.krn](../examples/01_hello_world.krn).
