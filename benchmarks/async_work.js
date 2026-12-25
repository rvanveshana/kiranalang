async function work(n) {
    return n * 3 + 1;
}
(async () => {
    let total = 0;
    for (let i = 0; i < 200; i++) {
        const t1 = work(i);
        const t2 = work(i + 1);
        total += (await t1) + (await t2);
    }
    console.log(total);
})();
