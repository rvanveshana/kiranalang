let total = 0;
let i = 0;
while (i < 5000) {
    const d = { a: i, b: i + 1, c: i + 2 };
    d.d = i + 3;
    total += d.a + d.d;
    delete d.b;
    i++;
}
console.log(total);
