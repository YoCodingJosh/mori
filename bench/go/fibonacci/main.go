// Sum the Fibonacci numbers below the given index, each by naive recursion.
package main

import (
	"fmt"
	"os"
	"strconv"
)

func fibonacci(n int) int {
	if n == 0 {
		return 0
	}
	if n == 1 {
		return 1
	}
	return fibonacci(n-1) + fibonacci(n-2)
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "error: give a number")
		os.Exit(1)
	}
	n, err := strconv.Atoi(os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, "error: give a number")
		os.Exit(1)
	}
	sum := 0
	for i := 1; i < n; i++ {
		sum += fibonacci(i)
	}
	fmt.Println(sum)
}
