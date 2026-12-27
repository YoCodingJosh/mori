// Build full binary trees, one after another, and count each one's nodes.
package main

import (
	"fmt"
	"os"
	"strconv"
)

type tree struct{ left, right *tree }

func build(depth int) *tree {
	if depth == 0 {
		return &tree{}
	}
	return &tree{build(depth - 1), build(depth - 1)}
}

func count(t *tree) int {
	if t == nil {
		return 0
	}
	return 1 + count(t.left) + count(t.right)
}

func main() {
	numbers := make([]int, 2)
	for i := range numbers {
		if len(os.Args) < len(numbers)+1 {
			fmt.Fprintln(os.Stderr, "error: give the number of trees and their depth")
			os.Exit(1)
		}
		n, err := strconv.Atoi(os.Args[i+1])
		if err != nil {
			fmt.Fprintln(os.Stderr, "error: give the number of trees and their depth")
			os.Exit(1)
		}
		numbers[i] = n
	}
	total := 0
	for i := 0; i < numbers[0]; i++ {
		total += count(build(numbers[1]))
	}
	fmt.Println(total)
}
