let total = 0;
let i = 0;
while (i < 2000) {
    const raw = JSON.stringify({ id: i, name: "kirana", ok: true, score: 42 });
    const obj = JSON.parse(raw);
    total += obj.id + obj.score;
    i++;
}
console.log(total);
