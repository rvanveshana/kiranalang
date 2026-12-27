package main

import (
	"encoding/json"
	"fmt"
	"os"
	"time"
)

func fib(n int64) int64 {
	if n <= 1 {
		return n
	}
	return fib(n-1) + fib(n-2)
}

type Base struct{ v int64 }
func (b Base) Compute() int64 { return b.v * 2 }
type Child struct{ Base }
func (c Child) Compute() int64 { return c.Base.Compute() + 1 }

type Payload struct {
	ID   int64   `json:"id"`
	OK   bool    `json:"ok"`
	Vals []int64 `json:"vals"`
}

func main() {
	w := os.Args[1]
	switch w {
	case "cpu_loop":
		t0 := time.Now()
		var total int64
		for i := int64(0); i < 10000000; i++ {
			total += i % 7
		}
		fmt.Printf("%d %d\n", total, time.Since(t0).Milliseconds())
	case "cpu_fib":
		t0 := time.Now()
		res := fib(32)
		fmt.Printf("%d %d\n", res, time.Since(t0).Milliseconds())
	case "cpu_float":
		t0 := time.Now()
		acc := 1.0
		for i := 0; i < 5000000; i++ {
			acc = acc + 0.0000015*2.0 - 0.000001
		}
		check := 0
		if acc > 10.9 && acc < 11.1 {
			check = 11
		}
		fmt.Printf("%d %d\n", check, time.Since(t0).Milliseconds())
	case "buffers_dot":
		a := make([]float64, 10000)
		b := make([]float64, 10000)
		for i := range a {
			a[i] = 1.5
			b[i] = 2.0
		}
		t0 := time.Now()
		total := 0.0
		for r := 0; r < 200; r++ {
			s := 0.0
			for i := 0; i < 10000; i++ {
				s += a[i] * b[i]
			}
			total += s
		}
		check := 0
		if total > 5999999.0 && total < 6000001.0 {
			check = 6000000
		}
		fmt.Printf("%d %d\n", check, time.Since(t0).Milliseconds())
	case "oop_dispatch":
		t0 := time.Now()
		var total int64
		for i := int64(0); i < 100000; i++ {
			c := Child{Base{v: i}}
			total += c.Compute()
		}
		fmt.Printf("%d %d\n", total, time.Since(t0).Milliseconds())
	case "dict_churn":
		t0 := time.Now()
		d := make(map[int64]int64, 50000)
		for i := int64(0); i < 50000; i++ {
			d[i] = i * 3
		}
		var total int64
		for i := int64(0); i < 50000; i++ {
			total += d[i]
		}
		fmt.Printf("%d %d\n", total, time.Since(t0).Milliseconds())
	case "json_roundtrip":
		t0 := time.Now()
		var total int64
		for i := int64(0); i < 2000; i++ {
			raw, _ := json.Marshal(Payload{ID: i, OK: true, Vals: []int64{1, 2, 3, i}})
			var obj Payload
			_ = json.Unmarshal(raw, &obj)
			total += obj.ID
		}
		fmt.Printf("%d %d\n", total, time.Since(t0).Milliseconds())
	}
}
