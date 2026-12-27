# Build full binary trees, one after another, and count each one's nodes.
def make(depth)
  return [nil, nil] if depth == 0
  [make(depth - 1), make(depth - 1)]
end

def count(tree)
  return 0 if tree.nil?
  left, right = tree
  1 + count(left) + count(right)
end

abort("error: give the number of trees and their depth") if ARGV.length < 2
trees, depth = ARGV.first(2).map { |n| Integer(n, 10) }
total = 0
trees.times { total += count(make(depth)) }
puts total
