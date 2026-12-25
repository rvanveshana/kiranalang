let total = 0;
let i = 0;
while (i < 5000) {
    const xs = [5, 2, 8, 1, 9, 3];
    xs.sort((a, b) => a - b);
    xs.reverse();
    total += xs[0] + xs[5];
    i++;
}
console.log(total);
