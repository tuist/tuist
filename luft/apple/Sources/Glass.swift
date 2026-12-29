import SwiftUI

/// Liquid Glass where the OS has it (iOS and macOS 26), and the closest
/// earlier system style otherwise, so the app keeps its iOS 17 and macOS 14 floor.
extension View {
    @ViewBuilder func glassButtonStyle() -> some View {
        if #available(iOS 26, macOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }

    @ViewBuilder func prominentGlassButtonStyle() -> some View {
        if #available(iOS 26, macOS 26, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    /// A bar of glass controls over a scroll view's bottom edge. On iOS and macOS 26 the content
    /// scrolls under it and fades with the system's scroll edge effect instead of a rule.
    @ViewBuilder func bottomGlassBar(@ViewBuilder _ bar: () -> some View) -> some View {
        if #available(iOS 26, macOS 26, *) {
            safeAreaBar(edge: .bottom, content: bar)
        } else {
            safeAreaInset(edge: .bottom, content: bar)
        }
    }

    /// The conversation title's glass pill.
    @ViewBuilder func titlePill() -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            background(.bar, in: Capsule())
        }
    }

    /// A conversation opens at its latest message, while a short one stays at the top.
    /// While `following`, its end stays pinned when the visible area changes, such as when
    /// the keyboard opens or the reply grows, moving in the same animation as the bars.
    @ViewBuilder func openingAtLatest(following: Bool) -> some View {
        if #available(iOS 18, macOS 15, *) {
            defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
        } else {
            self
        }
    }

    @ViewBuilder func interactiveGlass(in shape: some Shape) -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.bar, in: shape)
        }
    }
}

extension ToolbarContent {
    /// Drops the glass iOS 26 puts behind a toolbar item, for items that draw their own.
    @ToolbarContentBuilder func sharedBackgroundHidden() -> some ToolbarContent {
        if #available(iOS 26, macOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

extension View {
    /// Luft's brand color for controls on iOS. The Mac already uses the accent from System
    /// Settings, and a tint there would also color every secondary bordered and glass button.
    @ViewBuilder func brandTint() -> some View {
        #if os(iOS)
            tint(Noora.primary)
        #else
            self
        #endif
    }

    /// A list row's icon or second line, readable on a selected row's accent fill too.
    func rowSecondary(accented: Bool = false) -> some View {
        modifier(RowSecondary(accented: accented))
    }

    /// iOS keeps 44-point touch targets; the Mac's pointer needs no extra height.
    @ViewBuilder func touchTarget() -> some View {
        #if os(iOS)
            frame(minHeight: 44)
        #else
            self
        #endif
    }
}

private struct RowSecondary: ViewModifier {
    let accented: Bool
    @Environment(\.backgroundProminence) private var backgroundProminence

    func body(content: Content) -> some View {
        content.foregroundStyle(
            backgroundProminence == .increased ? AnyShapeStyle(.primary.opacity(0.85))
                : accented ? AnyShapeStyle(Noora.primary) : AnyShapeStyle(.secondary)
        )
    }
}

#if os(iOS)
    /// Closes a sheet that has nothing to save, with the system's close symbol where iOS has one.
    struct CloseButton: View {
        let action: () -> Void

        var body: some View {
            if #available(iOS 26, *) {
                Button(role: .close, action: action)
            } else {
                Button("Close", action: action)
            }
        }
    }
#else
    /// A Mac sheet has no title bar: its title leads the content, and Cancel and the default
    /// button sit bottom trailing.
    struct MacSheet<Content: View>: View {
        let title: LocalizedStringKey
        let confirm: LocalizedStringKey
        let canConfirm: Bool
        let busy: Bool
        let action: () -> Void
        @ViewBuilder let content: Content
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.headline).padding([.horizontal, .top], 20)
                content.disabled(busy)
                HStack {
                    if busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(confirm, action: action)
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy || !canConfirm)
                }
                .padding(20)
            }
        }
    }
#endif
