package main
import (
	"fmt"
	"strings"
)
func main() {
	total := 0
	for i := 0; i < 5000; i++ {
		s := strings.ReplaceAll(strings.ToUpper(strings.TrimSpace("  hello kirana world  ")), "WORLD", "LANG")
		parts := strings.Split(s, " ")
		joined := strings.Join(parts, "-")
		total += len(joined)
	}
	fmt.Println(total)
}
