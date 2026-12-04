import SwiftUI

/// An agent's reply: Foundation's Markdown parse, drawn block by block in Noora's type.
struct MarkdownText: View {
    private let blocks: [Block]

    init(_ source: String) {
        blocks = Block.parse(source)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block.kind {
                case let .heading(level):
                    Text(block.text)
                        .font(level == 1 ? .title3.weight(.semibold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                case let .item(marker, depth):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: marker)
                            .monospacedDigit()
                            .foregroundStyle(Noora.labelSecondary)
                            .frame(minWidth: 14, alignment: .trailing)
                        Text(block.text)
                    }
                    .padding(.leading, CGFloat(depth) * 18)
                case let .code(language):
                    VStack(alignment: .leading, spacing: 6) {
                        if let language {
                            Text(verbatim: language).font(.caption2.weight(.medium)).foregroundStyle(Noora.labelSecondary)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(block.text).font(.footnote.monospaced()).fixedSize()
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Noora.backgroundTertiary, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Noora.border.opacity(0.6), lineWidth: 0.5))
                case .quote:
                    Text(block.text)
                        .foregroundStyle(Noora.labelSecondary)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Capsule().fill(Noora.border).frame(width: 3) }
                case .rule:
                    Divider().padding(.vertical, 4)
                case .paragraph:
                    Text(block.text)
                }
            }
        }
        .foregroundStyle(Noora.labelPrimary)
        .tint(Noora.primary)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Block: Identifiable {
    enum Kind {
        case paragraph
        case heading(Int)
        /// A list item's marker ("•" or "3.") and how deeply it is nested.
        case item(String, Int)
        case code(String?)
        case quote
        case rule
    }

    let id: Int
    let kind: Kind
    var text: AttributedString

    static func parse(_ source: String) -> [Block] {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            return [Block(id: 0, kind: .paragraph, text: AttributedString(source))]
        }
        var blocks: [Block] = []
        var current: PresentationIntent?
        for run in parsed.runs {
            var text = AttributedString(parsed[run.range])
            if let inline = run.inlinePresentationIntent, inline.contains(.code) {
                text.swiftUI.font = .body.monospaced()
                text.swiftUI.backgroundColor = Noora.backgroundTertiary
            }
            // Runs of one block share its intent; a new intent starts a new block.
            if let intent = run.presentationIntent, intent == current, !blocks.isEmpty {
                blocks[blocks.count - 1].text += text
            } else {
                current = run.presentationIntent
                blocks.append(Block(id: blocks.count, kind: kind(run.presentationIntent), text: text))
            }
        }
        return blocks
    }

    private static func kind(_ intent: PresentationIntent?) -> Kind {
        guard let components = intent?.components else { return .paragraph }
        var depth = -1
        var ordinal: Int?
        var ordered = false
        // Components run from the innermost block outward.
        for component in components.reversed() {
            switch component.kind {
            case .orderedList: ordered = true; depth += 1
            case .unorderedList: ordered = false; depth += 1
            case let .listItem(number): ordinal = number
            default: break
            }
        }
        for component in components {
            switch component.kind {
            case let .header(level): return .heading(level)
            case let .codeBlock(language): return .code(language?.isEmpty == false ? language : nil)
            case .thematicBreak: return .rule
            case .listItem: return .item(ordered ? "\(ordinal ?? 1)." : "•", max(depth, 0))
            case .blockQuote: return .quote
            default: continue
            }
        }
        return .paragraph
    }
}
