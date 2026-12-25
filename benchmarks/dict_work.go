package main
import "fmt"
func main() {
	total := 0
	for i := 0; i < 5000; i++ {
		d := map[string]int{"a": i, "b": i + 1, "c": i + 2}
		d["d"] = i + 3
		total += d["a"] + d["d"]
		delete(d, "b")
	}
	fmt.Println(total)
}
