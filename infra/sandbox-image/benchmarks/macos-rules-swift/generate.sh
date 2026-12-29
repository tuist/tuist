#!/usr/bin/env bash
# Writes the benchmark's sources: $1 swift_library modules (default 24), each
# importing the one before it and an objc_library, and a swift_binary that
# links them all.
set -euo pipefail
count=${1:-24}
cd "$(dirname "$0")"
rm -rf Sources && mkdir -p Sources/Store
cat > Sources/Store/Store.h <<'OBJC'
#import <Foundation/Foundation.h>
@interface Store : NSObject
- (NSInteger)totalFor:(NSArray<NSNumber *> *)values;
@end
OBJC
cat > Sources/Store/Store.m <<'OBJC'
#import "Store.h"
@implementation Store
- (NSInteger)totalFor:(NSArray<NSNumber *> *)values {
  NSInteger total = 0;
  for (NSNumber *value in values) total += value.integerValue;
  return total;
}
@end
OBJC
for i in $(seq 1 "$count"); do
  mkdir -p "Sources/Model$i"
  previous=""
  [ "$i" -gt 1 ] && previous="import Model$((i - 1))"
  cat > "Sources/Model$i/Model$i.swift" <<SWIFT
import Foundation
import Store
$previous

public struct Model$i<Element: Numeric & Comparable & Sendable>: Sendable {
  public let values: [Element]
  public init(_ values: [Element]) { self.values = values }
  public func total() -> Element { values.reduce(0, +) }
  public func sorted() -> [Element] { values.sorted() }
}

public enum Shape$i: String, CaseIterable, Codable { case circle, square, triangle }

public func describe$i() -> Int {
  Store().total(for: Shape$i.allCases.map { NSNumber(value: \$0.rawValue.count) })
}
SWIFT
done
cat > Sources/main.swift <<SWIFT
import Model$count
print("macOS rules_swift benchmark: $count modules, \(describe$count())")
SWIFT
