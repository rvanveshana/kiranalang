package main
import "fmt"
func main() {
	var total int64 = 0
	for i := int64(0); i < 1000000; i++ {
		total += i % 7
	}
	fmt.Println(total)
}
