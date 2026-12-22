// bench/matmul.mori in Go: the same loops over a slice of rows.
package main

import (
	"fmt"
	"os"
	"strconv"
)

func matrix(size int, cell func(i, j int) float64) [][]float64 {
	rows := make([][]float64, size)
	for i := range rows {
		rows[i] = make([]float64, size)
		for j := range rows[i] {
			rows[i][j] = cell(i, j)
		}
	}
	return rows
}

func main() {
	size, _ := strconv.Atoi(os.Args[1])
	a := matrix(size, func(i, j int) float64 { return float64(i * j % 7) })
	b := matrix(size, func(i, j int) float64 { return float64(i+j) * 0.5 })
	c := matrix(size, func(i, j int) float64 { return 0 })
	for i := 0; i < size; i++ {
		for j := 0; j < size; j++ {
			sum := 0.0
			for k := 0; k < size; k++ {
				sum += a[i][k] * b[k][j]
			}
			c[i][j] = sum
		}
	}
	trace := 0.0
	for i := 0; i < size; i++ {
		trace += c[i][i]
	}
	fmt.Printf("%.1f\n", trace)
}
