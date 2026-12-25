total = 0
i = 0
while i < 5000:
    xs = [5, 2, 8, 1, 9, 3]
    xs.sort()
    xs.reverse()
    total = total + xs[0] + xs[5]
    i = i + 1
print(total)
