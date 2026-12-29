#!/usr/bin/env bash
# Writes the benchmark's sources: $1 layers (default 4) of $2 swift_library
# modules (default 32), each of three files, importing two modules of the
# layer below, and a swift_binary that links the top layer.
set -euo pipefail
layers=${1:-4}
width=${2:-32}
cd "$(dirname "$0")"
rm -rf Sources && mkdir -p Sources
printf 'LAYERS = %d\nWIDTH = %d\n' "$layers" "$width" > shape.bzl
for layer in $(seq 1 "$layers"); do
  for m in $(seq 1 "$width"); do
    name="L${layer}M${m}"
    dir="Sources/$name"
    mkdir -p "$dir"
    imports="import Foundation"
    uses="0"
    if [ "$layer" -gt 1 ]; then
      a="L$((layer - 1))M$m"
      b="L$((layer - 1))M$(( (m % width) + 1 ))"
      imports="$imports
import $a
import $b"
      uses="${a}Catalog().score() + ${b}Catalog().score()"
    fi
    cat > "$dir/Model.swift" <<SWIFT
$imports

public struct ${name}Item<Value: Numeric & Comparable & Codable & Sendable>: Codable, Sendable, Hashable where Value: Hashable {
  public let id: Int
  public let values: [Value]
  public init(id: Int, values: [Value]) { self.id = id; self.values = values }
  public var total: Value { values.reduce(0, +) }
  public var largest: Value? { values.max() }
  public func scaled(by factor: Value) -> Self { Self(id: id, values: values.map { \$0 * factor }) }
}

public enum ${name}Kind: String, CaseIterable, Codable, Sendable { case alpha, beta, gamma, delta, epsilon }
SWIFT
    cat > "$dir/Store.swift" <<SWIFT
import Foundation

public actor ${name}Store {
  private var items: [Int: ${name}Item<Int>] = [:]
  public init() {}
  public func put(_ item: ${name}Item<Int>) { items[item.id] = item }
  public func get(_ id: Int) -> ${name}Item<Int>? { items[id] }
  public func totals() -> [Int: Int] { items.mapValues(\\.total) }
  public func encoded() throws -> Data { try JSONEncoder().encode(Array(items.values)) }
}
SWIFT
    cat > "$dir/Catalog.swift" <<SWIFT
$imports

public struct ${name}Catalog: Sendable {
  public init() {}
  public func items() -> [${name}Item<Int>] {
    (0..<16).map { i in ${name}Item(id: i, values: ${name}Kind.allCases.map { \$0.rawValue.count * i }) }
  }
  public func score() -> Int {
    items().map(\\.total).reduce(0, +) + ($uses)
  }
}
SWIFT
  done
done
{
  echo "import Foundation"
  for m in $(seq 1 "$width"); do echo "import L${layers}M${m}"; done
  echo "var score = 0"
  for m in $(seq 1 "$width"); do echo "score += L${layers}M${m}Catalog().score()"; done
  echo "print(\"macOS rules_swift wide benchmark: $layers x $width modules, score \\(score)\")"
} > Sources/main.swift
