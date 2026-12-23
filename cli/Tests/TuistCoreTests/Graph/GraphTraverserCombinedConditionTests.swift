import TestCoverageAttribution
import Testing
import XcodeGraph
@testable import TuistCore

@Suite(.coverageAttribution)
struct GraphTraverserCombinedConditionTests {
    @Test
    func unconditionalGraphDoesNotRequireReachability() {
        let root = GraphDependency.target(name: "Root", path: "/")
        let destination = GraphDependency.target(name: "Destination", path: "/")
        let subject = GraphTraverser(graph: .test())

        #expect(subject.combinedCondition(to: destination, from: root) == .condition(nil))
    }

    @Test
    func conditionalClosurePreservesUnrelatedAndMissingPaths() throws {
        let ancestor = GraphDependency.target(name: "Ancestor", path: "/")
        let root = GraphDependency.target(name: "Root", path: "/")
        let child = GraphDependency.target(name: "Child", path: "/")
        let leaf = GraphDependency.target(name: "Leaf", path: "/")
        let unrelated = GraphDependency.target(name: "Unrelated", path: "/")
        let missing = GraphDependency.target(name: "Missing", path: "/")
        let subject = GraphTraverser(graph: .test(
            dependencies: [ancestor: [root], root: [child], child: [leaf]],
            dependencyConditions: [GraphEdge(from: root, to: child): try #require(.when([.ios]))]
        ))

        #expect(subject.combinedCondition(to: missing, from: unrelated) == .condition(nil))
        #expect(subject.combinedCondition(to: missing, from: ancestor) == .condition(nil))
        #expect(subject.combinedCondition(to: missing, from: root) == .incompatible)
        #expect(subject.combinedCondition(to: missing, from: leaf) == .incompatible)
        #expect(subject.combinedCondition(to: child, from: unrelated) == .incompatible)
        #expect(subject.combinedCondition(to: child, from: leaf) == .incompatible)
        #expect(subject.combinedCondition(to: leaf, from: ancestor) == .condition(.when([.ios])))
    }

    @Test
    func directTargetConditionTakesPrecedenceOverIndirectPath() throws {
        let root = GraphDependency.target(name: "Root", path: "/")
        let intermediate = GraphDependency.target(name: "Intermediate", path: "/")
        let destination = GraphDependency.target(name: "Destination", path: "/")
        let subject = GraphTraverser(graph: .test(
            dependencies: [root: [intermediate, destination], intermediate: [destination]],
            dependencyConditions: [
                GraphEdge(from: root, to: destination): try #require(.when([.ios])),
                GraphEdge(from: root, to: intermediate): try #require(.when([.macos])),
            ]
        ))

        #expect(subject.combinedCondition(to: destination, from: root) == .condition(.when([.ios])))
    }

    @Test
    func intersectsEdgesBeforeMergingPaths() throws {
        let root = GraphDependency.target(name: "Root", path: "/")
        let ios = GraphDependency.target(name: "IOS", path: "/")
        let macos = GraphDependency.target(name: "MacOS", path: "/")
        let incompatible = GraphDependency.target(name: "Incompatible", path: "/")
        let destination = GraphDependency.target(name: "Destination", path: "/")
        let subject = GraphTraverser(graph: .test(
            dependencies: [
                root: [ios, macos, incompatible],
                ios: [destination],
                macos: [destination],
                incompatible: [destination],
            ],
            dependencyConditions: [
                GraphEdge(from: root, to: ios): try #require(.when([.ios])),
                GraphEdge(from: root, to: macos): try #require(.when([.ios, .macos])),
                GraphEdge(from: macos, to: destination): try #require(.when([.macos])),
                GraphEdge(from: root, to: incompatible): try #require(.when([.tvos])),
                GraphEdge(from: incompatible, to: destination): try #require(.when([.ios])),
            ]
        ))

        #expect(subject.combinedCondition(to: destination, from: ios) == .condition(nil))
        #expect(subject.combinedCondition(to: destination, from: root) == .condition(.when([.ios, .macos])))
    }

    @Test
    func cachesOriginsSeparatelyForEachDestination() throws {
        let left = GraphDependency.target(name: "Left", path: "/")
        let right = GraphDependency.target(name: "Right", path: "/")
        let first = GraphDependency.target(name: "First", path: "/")
        let second = GraphDependency.target(name: "Second", path: "/")
        let subject = GraphTraverser(graph: .test(
            dependencies: [left: [first, second], right: [first, second]],
            dependencyConditions: [
                GraphEdge(from: left, to: first): try #require(.when([.ios])),
                GraphEdge(from: left, to: second): try #require(.when([.macos])),
                GraphEdge(from: right, to: first): try #require(.when([.macos])),
                GraphEdge(from: right, to: second): try #require(.when([.ios])),
            ]
        ))

        for _ in 0 ..< 2 {
            #expect(subject.combinedCondition(to: first, from: left) == .condition(.when([.ios])))
            #expect(subject.combinedCondition(to: second, from: left) == .condition(.when([.macos])))
            #expect(subject.combinedCondition(to: first, from: right) == .condition(.when([.macos])))
            #expect(subject.combinedCondition(to: second, from: right) == .condition(.when([.ios])))
        }
    }

    @Test(arguments: [
        (.static, .when([.ios])),
        (.dynamic, .when([.ios, .macos])),
    ] as [(BinaryLinking, PlatformCondition?)])
    func directXCFrameworkConditionRespectsDynamicLinkBoundary(
        linking: BinaryLinking, expectedCondition: PlatformCondition?
    ) throws {
        let root = GraphDependency.target(name: "Root", path: "/")
        let destination = GraphDependency.testXCFramework(path: "/Destination.xcframework", linking: linking)
        let intermediate = GraphDependency.testXCFramework(path: "/Intermediate.xcframework", linking: .dynamic)
        let subject = GraphTraverser(graph: .test(
            dependencies: [root: [destination, intermediate], intermediate: [destination]],
            dependencyConditions: [
                GraphEdge(from: root, to: destination): try #require(.when([.ios])),
                GraphEdge(from: root, to: intermediate): try #require(.when([.macos])),
            ]
        ))

        #expect(subject.combinedCondition(to: destination, from: root) == .condition(expectedCondition))
    }
}
