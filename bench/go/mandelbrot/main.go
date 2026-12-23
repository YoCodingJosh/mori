// bench/mandelbrot.mori in Go: float64 conversions round products before addition (D0123).
package main

import (
	"fmt"
	"os"
	"strconv"
)

func steps(cr, ci float64, limit int) int {
	x, y := 0.0, 0.0
	for i := 0; i < limit; i++ {
		xx, yy := float64(x*x), float64(y*y)
		if xx+yy > 4.0 {
			return i
		}
		y = float64(2.0*x*y) + ci
		x = xx - yy + cr
	}
	return limit
}

func main() {
	size, _ := strconv.Atoi(os.Args[1])
	scale := 2.0 / float64(size)
	total := 0
	for i := 0; i < size; i++ {
		for j := 0; j < size; j++ {
			total += steps(float64(float64(i)*scale)-1.5, float64(float64(j)*scale)-1.0, 200)
		}
	}
	fmt.Println(total)
}
