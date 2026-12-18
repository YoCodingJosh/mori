# Find the smallest edit distance over all ordered pairs of distinct indices.
def distance(a, b)
  a, b = b, a if b.length < a.length
  m = a.length
  prev = (0..m).to_a
  curr = Array.new(m + 1)
  1.upto(b.length) do |i|
    curr[0] = i
    1.upto(m) do |j|
      cost = a[j - 1] == b[i - 1] ? 0 : 1
      curr[j] = [prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost].min
    end
    prev, curr = curr, prev
  end
  prev[m]
end

words = ARGV.map(&:codepoints)
least = -1
times = 0
words.each_with_index do |a, i|
  words.each_with_index do |b, j|
    next if i == j
    d = distance(a, b)
    least = d if least == -1 || d < least
    times += 1
  end
end
puts "times: #{times}"
puts "min_distance: #{least}"
