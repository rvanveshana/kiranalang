package main
import "fmt"
type Base struct{ v int }
func (b Base) Compute() int { return b.v * 2 }
type Child struct{ Base }
func (c Child) Compute() int { return c.Base.Compute() + 1 }
func main() {
	total := 0
	for i := 0; i < 20000; i++ {
		c := Child{Base{v: i}}
		total += c.Compute()
	}
	fmt.Println(total)
}
