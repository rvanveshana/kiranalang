package main
import "fmt"
func work(n int, ch chan int) {
	ch <- n*3 + 1
}
func main() {
	total := 0
	ch1 := make(chan int, 1)
	ch2 := make(chan int, 1)
	for i := 0; i < 200; i++ {
		go work(i, ch1)
		go work(i+1, ch2)
		total += <-ch1 + <-ch2
	}
	fmt.Println(total)
}
