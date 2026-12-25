total = 0
i = 0
while i < 5000:
    s = "  hello kirana world  ".strip().upper().replace("WORLD", "LANG")
    parts = s.split(" ")
    joined = "-".join(parts)
    total = total + len(joined)
    i = i + 1
print(total)
