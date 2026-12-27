const w = process.argv[2];
const now = () => Number(process.hrtime.bigint()) / 1e6;

if (w === "cpu_loop") {
  const t0 = now();
  let total = 0;
  for (let i = 0; i < 10000000; i++) total += i % 7;
  console.log(`${total} ${Math.trunc(now() - t0)}`);
} else if (w === "cpu_fib") {
  function fib(n) { return n <= 1 ? n : fib(n - 1) + fib(n - 2); }
  const t0 = now();
  const res = fib(32);
  console.log(`${res} ${Math.trunc(now() - t0)}`);
} else if (w === "cpu_float") {
  const t0 = now();
  let acc = 1.0;
  for (let i = 0; i < 5000000; i++) acc = acc + 0.0000015 * 2.0 - 0.000001;
  const check = acc > 10.9 && acc < 11.1 ? 11 : 0;
  console.log(`${check} ${Math.trunc(now() - t0)}`);
} else if (w === "buffers_dot") {
  const a = new Float64Array(10000).fill(1.5);
  const b = new Float64Array(10000).fill(2.0);
  const t0 = now();
  let total = 0.0;
  for (let r = 0; r < 200; r++) {
    let s = 0.0;
    for (let i = 0; i < 10000; i++) s += a[i] * b[i];
    total += s;
  }
  const check = total > 5999999.0 && total < 6000001.0 ? 6000000 : 0;
  console.log(`${check} ${Math.trunc(now() - t0)}`);
} else if (w === "oop_dispatch") {
  class Base { constructor(v) { this.v = v; } compute() { return this.v * 2; } }
  class Child extends Base { compute() { return super.compute() + 1; } }
  const t0 = now();
  let total = 0;
  for (let i = 0; i < 100000; i++) total += new Child(i).compute();
  console.log(`${total} ${Math.trunc(now() - t0)}`);
} else if (w === "dict_churn") {
  const t0 = now();
  const d = new Map();
  for (let i = 0; i < 50000; i++) d.set(i, i * 3);
  let total = 0;
  for (let i = 0; i < 50000; i++) total += d.get(i);
  console.log(`${total} ${Math.trunc(now() - t0)}`);
} else if (w === "json_roundtrip") {
  const t0 = now();
  let total = 0;
  for (let i = 0; i < 2000; i++) {
    const raw = JSON.stringify({ id: i, ok: true, vals: [1, 2, 3, i] });
    const obj = JSON.parse(raw);
    total += obj.id;
  }
  console.log(`${total} ${Math.trunc(now() - t0)}`);
}
