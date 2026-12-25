class Base {
    constructor(v) { this.v = v; }
    compute() { return this.v * 2; }
}
class Child extends Base {
    compute() { return super.compute() + 1; }
}
let total = 0;
for (let i = 0; i < 20000; i++) {
    const c = new Child(i);
    total += c.compute();
}
console.log(total);
