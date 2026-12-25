package main
import (
	"fmt"
	"sort"
)
func main() {
	total := 0
	for i := 0; i < 5000; i++ {
		xs := []int{5, 2, 8, 1, 9, 3}
		sort.Ints(xs)
		for l, r := 0, len(xs)-1; l < r; l, r = l+1, r-1 {
			xs[l], xs[r] = xs[r], xs[l]
		}
		total += xs[0] + xs[5]
	}
	fmt.Println(total)
}
