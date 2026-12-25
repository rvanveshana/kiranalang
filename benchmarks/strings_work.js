let total = 0;
let i = 0;
while (i < 5000) {
    const s = "  hello kirana world  ".trim().toUpperCase().replace("WORLD", "LANG");
    const parts = s.split(" ");
    const joined = parts.join("-");
    total += joined.length;
    i++;
}
console.log(total);
