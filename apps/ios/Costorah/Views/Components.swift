import SwiftUI

struct GoButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .background(Theme.go.opacity(configuration.isPressed ? 0.8 : 1))
            .foregroundStyle(Theme.onGo)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .opacity(enabled ? 1 : 0.4)
    }
}

struct PlainBlockButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.vertical, 14)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .background(Theme.panel)
            .foregroundStyle(Theme.paper)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline)
            .foregroundStyle(Theme.quiet)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct LinkButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline)
            .underline()
            .multilineTextAlignment(.leading)
            .foregroundStyle(Theme.go)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A button for work that takes a moment: it shows a spinner while its own work runs, and waits while other work does.
struct ActionButton: View {
    enum Kind { case go, plain }

    @EnvironmentObject private var model: AppModel
    @State private var working = false
    private let title: String
    private let systemImage: String?
    private let kind: Kind
    private let waits: Bool
    private let action: () async -> Void

    /// `waits: false` is for work that must start whatever else is going on.
    init(_ title: String, systemImage: String? = nil, kind: Kind = .go, waits: Bool = true, action: @escaping () async -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.kind = kind
        self.waits = waits
        self.action = action
    }

    var body: some View {
        let button = Button {
            working = true
            Task {
                await action()
                working = false
            }
        } label: {
            HStack(spacing: 8) {
                if working {
                    ProgressView().tint(kind == .go ? Theme.onGo : Theme.paper)
                } else if let systemImage {
                    Image(systemName: systemImage).accessibilityHidden(true)
                }
                Text(title)
            }
        }
        .disabled(working || (waits && model.busy))
        switch kind {
        case .go: button.buttonStyle(GoButton())
        case .plain: button.buttonStyle(PlainBlockButton())
        }
    }
}

/// Two buttons side by side when both fit on one line, else one above the other.
struct ButtonPair<Main: View, Other: View>: View {
    @ViewBuilder var main: Main
    @ViewBuilder var other: Other

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                main.fixedSize(horizontal: true, vertical: false)
                other
            }
            VStack {
                main
                other
            }
        }
    }
}

/// A row that puts its trailing part below when the text is very large.
struct AdaptiveRow<Lead: View, Trail: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    @ViewBuilder var lead: Lead
    @ViewBuilder var trail: Trail

    var body: some View {
        if size.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                lead
                trail
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .top) {
                lead
                Spacer()
                trail
            }
        }
    }
}

/// A text field that takes the tap anywhere in its box.
struct InputField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Theme.quiet)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .autocorrectionDisabled()
                .focused($focused)
                .accessibilityLabel(title)
                .padding(12)
                .frame(minHeight: 46)
                .background(Theme.panel)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
                .onTapGesture { focused = true }
        }
    }
}

struct Notice: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.orange.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// Says that what is on screen may be old, and since when.
func offlineText(since read: Date?, why: String) -> String {
    let when = read.map { "This may be out of date. Last updated \($0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened))." } ?? "Nothing loaded yet."
    return "\(when) The app keeps trying. (\(why))"
}
