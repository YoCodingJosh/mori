# Compute Takeuchi's function, by plain recursion.
def tak(x, y, z)
  return z if y >= x
  tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y))
end

abort("error: give three numbers") if ARGV.length < 3
puts tak(*ARGV.first(3).map { |n| Integer(n, 10) })
