// Messages around a ring of goroutines, each reading its own channel: ring.mori in Go.
package main

import (
	"fmt"
	"os"
	"strconv"
)

// Passes each token on until it has made its hops, then hands it to done.
func relay(inbox <-chan int, next chan<- int, done chan<- int, hops int) {
	for made := range inbox {
		if made == hops {
			done <- made
		} else {
			next <- made + 1
		}
	}
}

func number(i int) int {
	if len(os.Args) > i {
		if n, err := strconv.Atoi(os.Args[i]); err == nil {
			return n
		}
	}
	fmt.Fprintln(os.Stderr, "error: give the number of actors, tokens and hops")
	os.Exit(1)
	return 0
}

func main() {
	actors, tokens, hops := number(1), number(2), number(3)
	if actors < 1 || tokens < 1 || hops < 0 {
		fmt.Fprintln(os.Stderr, "error: give the number of actors, tokens and hops")
		os.Exit(1)
	}
	// Unbuffered while there are fewer tokens than goroutines, as Go's ring benchmarks
	// are. With more, every goroutine could hold a token while it waits to send one, so
	// each channel holds as many as could pile up on it.
	inboxes := make([]chan int, actors)
	for i := range inboxes {
		inboxes[i] = make(chan int, tokens/actors)
	}
	done := make(chan int, tokens)
	for i := range inboxes {
		go relay(inboxes[i], inboxes[(i+1)%actors], done, hops)
	}
	for k := 0; k < tokens; k++ {
		inboxes[k*actors/tokens] <- 0
	}
	total := 0
	for k := 0; k < tokens; k++ {
		total += <-done
	}
	fmt.Printf("%d tokens made %d hops around %d actors\n", tokens, total, actors)
}
