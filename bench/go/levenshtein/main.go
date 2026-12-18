// Find the smallest edit distance over all ordered pairs of distinct indices.
package main

import (
	"fmt"
	"os"
)

func distance(a, b []rune) int {
	if len(b) < len(a) {
		a, b = b, a
	}
	prev := make([]int, len(a)+1)
	curr := make([]int, len(a)+1)
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(b); i++ {
		curr[0] = i
		for j := 1; j <= len(a); j++ {
			cost := 1
			if a[j-1] == b[i-1] {
				cost = 0
			}
			curr[j] = min(prev[j]+1, curr[j-1]+1, prev[j-1]+cost)
		}
		prev, curr = curr, prev
	}
	return prev[len(a)]
}

func main() {
	words := make([][]rune, len(os.Args)-1)
	for i, arg := range os.Args[1:] {
		words[i] = []rune(arg)
	}
	least, times := -1, 0
	for i, a := range words {
		for j, b := range words {
			if i == j {
				continue
			}
			d := distance(a, b)
			if least == -1 || d < least {
				least = d
			}
			times++
		}
	}
	fmt.Printf("times: %d\nmin_distance: %d\n", times, least)
}
