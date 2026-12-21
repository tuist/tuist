#!/usr/bin/env bash
# Writes the benchmark's sources: $1 Swift modules and $1 Objective-C files
# (default 24), each compiled by its own remote action, plus a main that the
# link action builds them into.
set -euo pipefail
count=${1:-24}
cd "$(dirname "$0")"
rm -rf Sources && mkdir -p Sources
for i in $(seq 1 "$count"); do
  cat > "Sources/Model$i.swift" <<SWIFT
public struct Model$i<Element: Numeric & Comparable>: Sendable where Element: Sendable {
  public let values: [Element]
  public init(_ values: [Element]) { self.values = values }
  public func total() -> Element { values.reduce(0, +) }
  public func sorted() -> [Element] { values.sorted() }
  public func scaled(by factor: Element) -> Model$i { Model$i(values.map { \$0 * factor }) }
}

public enum Shape$i: CaseIterable, Codable { case circle, square, triangle, hexagon }

public func describe$i(_ shapes: [Shape$i]) -> [String: Int] {
  Dictionary(grouping: shapes, by: { "\(\$0)" }).mapValues(\.count)
}
SWIFT
  cat > "Sources/Store$i.m" <<OBJC
#import <Foundation/Foundation.h>

@interface Store$i : NSObject
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *counts;
- (NSInteger)totalFor:(NSArray<NSString *> *)keys;
@end

@implementation Store$i
- (NSInteger)totalFor:(NSArray<NSString *> *)keys {
  __block NSInteger total = 0;
  [keys enumerateObjectsUsingBlock:^(NSString *key, NSUInteger idx, BOOL *stop) {
    total += [self.counts[key] integerValue] + (NSInteger)idx;
  }];
  return total;
}
@end
OBJC
done
cat > Sources/main.swift <<SWIFT
print("macOS remote execution benchmark: $count Swift modules and $count Objective-C files")
SWIFT
