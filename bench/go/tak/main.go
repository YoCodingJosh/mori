// Compute Takeuchi's function, by plain recursion.
package main

import (
	"fmt"
	"os"
	"strconv"
)

func tak(x, y, z int) int {
	if y >= x {
		return z
	}
	return tak(tak(x-1, y, z), tak(y-1, z, x), tak(z-1, x, y))
}

func main() {
	numbers := make([]int, 3)
	for i := range numbers {
		if len(os.Args) < len(numbers)+1 {
			fmt.Fprintln(os.Stderr, "error: give three numbers")
			os.Exit(1)
		}
		n, err := strconv.Atoi(os.Args[i+1])
		if err != nil {
			fmt.Fprintln(os.Stderr, "error: give three numbers")
			os.Exit(1)
		}
		numbers[i] = n
	}
	fmt.Println(tak(numbers[0], numbers[1], numbers[2]))
}
