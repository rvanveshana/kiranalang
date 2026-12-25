package main
import (
	"encoding/json"
	"fmt"
)
type Payload struct {
	ID    int    `json:"id"`
	Name  string `json:"name"`
	OK    bool   `json:"ok"`
	Score int    `json:"score"`
}
func main() {
	total := 0
	for i := 0; i < 2000; i++ {
		raw, _ := json.Marshal(Payload{ID: i, Name: "kirana", OK: true, Score: 42})
		var obj Payload
		_ = json.Unmarshal(raw, &obj)
		total += obj.ID + obj.Score
	}
	fmt.Println(total)
}
