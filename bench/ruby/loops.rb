# Update each element of an array INNER times, then add a random offset.
def argument(index, fallback)
  return fallback if index >= ARGV.length
  Integer(ARGV[index], 10, exception: false) || abort("error: give a number")
end

# Mori's remainder has the sign of the dividend, which is always nonnegative here.
u = argument(0, 0).abs
outer = argument(1, 10_000)
inner = argument(2, 100_000)
abort("error: give a nonzero divisor and a positive outer size") if u == 0 || outer <= 0

r = rand(outer)
a = Array.new(outer, 0)
outer.times do |i|
  inner.times { |j| a[i] += j % u }
  a[i] += r
end
puts a[r]
