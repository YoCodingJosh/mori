// bench/nbody.mori in Go: the same steps, with the bodies in a slice and changed in place.
// float64 conversions round products before addition (D0123).
package main

import (
	"fmt"
	"math"
	"os"
	"strconv"
)

type body struct{ x, y, z, vx, vy, vz, mass float64 }

func main() {
	steps, _ := strconv.Atoi(os.Args[1])
	bodies := make([]body, 5)
	for i := range bodies {
		f := float64(i)
		bodies[i] = body{f * 1.5, float64(f*0.7) + 1.0, 0.3 * f, 0.01 * f, 0.02, 0.0, 1.0 + f}
	}
	dt := 0.001
	for step := 0; step < steps; step++ {
		for i := 0; i < 5; i++ {
			for j := i + 1; j < 5; j++ {
				a, b := &bodies[i], &bodies[j]
				dx, dy, dz := a.x-b.x, a.y-b.y, a.z-b.z
				square := float64(dx*dx) + float64(dy*dy) + float64(dz*dz) + 0.01
				pull := dt / (square * math.Sqrt(square))
				onA, onB := b.mass*pull, a.mass*pull
				a.vx -= float64(dx * onA)
				a.vy -= float64(dy * onA)
				a.vz -= float64(dz * onA)
				b.vx += float64(dx * onB)
				b.vy += float64(dy * onB)
				b.vz += float64(dz * onB)
			}
		}
		for i := range bodies {
			b := &bodies[i]
			b.x += float64(dt * b.vx)
			b.y += float64(dt * b.vy)
			b.z += float64(dt * b.vz)
		}
	}
	for i, b := range bodies {
		if i > 0 {
			fmt.Print(" ")
		}
		fmt.Printf("%.6f", b.x)
	}
	fmt.Println()
}
