// Update each element of a slice INNER times, then add a random offset.
package main

import (
	"fmt"
	"math/rand"
	"os"
	"strconv"
)

func argument(index, fallback int) int {
	if index >= len(os.Args) {
		return fallback
	}
	n, err := strconv.Atoi(os.Args[index])
	if err != nil {
		fmt.Fprintln(os.Stderr, "error: give a number")
		os.Exit(1)
	}
	return n
}

func main() {
	u := argument(1, 0)
	outer := argument(2, 10_000)
	inner := argument(3, 100_000)
	if u == 0 || outer <= 0 {
		fmt.Fprintln(os.Stderr, "error: give a nonzero divisor and a positive outer size")
		os.Exit(1)
	}
	r := rand.Intn(outer)
	a := make([]int, outer)
	for i := range a {
		for j := 0; j < inner; j++ {
			a[i] += j % u
		}
		a[i] += r
	}
	fmt.Println(a[r])
}
