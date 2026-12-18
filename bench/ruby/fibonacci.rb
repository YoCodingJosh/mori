# Sum the Fibonacci numbers below the given index, each by naive recursion.
def fibonacci(n)
  return 0 if n == 0
  return 1 if n == 1
  fibonacci(n - 1) + fibonacci(n - 2)
end

n = Integer(ARGV[0], 10, exception: false) || abort("error: give a number")
sum = 0
(1...n).each { |i| sum += fibonacci(i) }
puts sum
