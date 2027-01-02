import SwiftUI

/// The one light for something that runs or does not. What finished with a result has a `ResultGlyph` instead.
/// `pulsing` is for work in flight; Reduce Motion keeps it still.
struct StatusDot: View {
    let color: Color
    var size = Tile.dot
    var pulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle().fill(color)
            .frame(width: size, height: size)
            .opacity(pulsing && dim ? 0.35 : 1)
            .motion(Motion.snappy, value: color)
            .onAppear { animate(pulsing) }
            .onChange(of: pulsing) { _, now in animate(now) }
            .accessibilityHidden(true)
    }

    private func animate(_ on: Bool) {
        guard on, !reduceMotion else { dim = false; return }
        Motion.animate(Motion.heavy.repeatForever(autoreverses: true)) { dim = true }
    }
}

/// The same light from an engine's own state word.
struct StateDot: View {
    let state: String
    var size = Tile.dot
    var body: some View { StatusDot(color: Self.color(state), size: size) }

    static func color(_ state: String) -> Color {
        switch state {
        case "running": Status.running
        case "dead", "failed": Status.error
        case "incomplete": Status.warning
        default: Status.idle
        }
    }
}

/// How a job, build or step ended: a shape and a colour, so it reads without either one.
struct ResultGlyph: View {
    enum Result { case none, waiting, running, passed, warning, failed, stopped }
    let result: Result

    private var look: (symbol: String, tint: Color) {
        switch result {
        case .none: ("circle", .secondary)
        case .waiting: ("clock", .secondary)
        case .running: ("circle.dotted", .secondary)
        case .passed: ("checkmark.circle.fill", Status.runningInk)
        case .warning: ("exclamationmark.circle.fill", Status.warningInk)
        case .failed: ("xmark.circle.fill", Status.errorInk)
        case .stopped: ("minus.circle.fill", .secondary)
        }
    }

    var body: some View {
        Image(systemName: look.symbol).foregroundStyle(look.tint).imageScale(.large)
            .symbolEffect(.rotate, isActive: result == .running)
    }
}

/// The dot and its word, wherever a state is spelled out.
struct StateLabel: View {
    let state: String
    var pending: String?
    /// Words to show when `state` is not one `Fmt.state` knows; the colour still follows `state`.
    var label: String?
    var body: some View {
        HStack(spacing: Space.xs) {
            if pending != nil { ProgressView().controlSize(.mini) } else { StateDot(state: state) }
            Text(pending ?? label ?? Fmt.state(state)).contentTransition(.interpolate)
                .foregroundStyle(pending == nil && state == "running" ? AnyShapeStyle(Status.runningInk)
                                 : pending == nil && (state == "dead" || state == "failed") ? AnyShapeStyle(Status.errorInk)
                                 : AnyShapeStyle(.secondary))
        }
        .font(.callout)
        .motion(Motion.snappy, value: pending)
        .motion(Motion.snappy, value: state)
    }
}

extension EnvironmentValues {
    /// The docs page for the page being shown, linked from its full-size empty state. `DetailRouter` sets it.
    @Entry var docsURL: URL?
}

/// A page or pane with nothing to show. Centred a little above the middle, with a tinted symbol tile, one line of
/// guidance, an optional copyable command and up to two buttons. `compact` is for detail panes and search misses.
struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var command: String?
    var action: (title: String, disabled: Bool, run: () -> Void)?
    var secondary: (title: String, run: () -> Void)?
    var hint: String?
    var compact = false
    @Environment(\.productTone) private var tone
    @Environment(\.docsURL) private var docs

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            content
            Spacer(minLength: 0)
            Spacer(minLength: 0)   // two below, one above: the block sits at about a third of the height
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .swapsIn()
    }

    private var content: some View {
        VStack(spacing: compact ? 6 : 8) {
            // One spoken element with a heading role, as the system placeholder it replaces had.
            VStack(spacing: compact ? 6 : 8) {
                tile.padding(.bottom, compact ? 2 : 6)
                Text(title).font(compact ? .headline : .title3.weight(.semibold))
                    .textSelection(.enabled)
                if !message.isEmpty {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(message.isEmpty ? title : "\(title). \(message)")
            .accessibilityAddTraits(.isHeader)
            if let command {
                CommandBlock(command: command).frame(maxWidth: 420).padding(.top, Space.s)
            }
            if action != nil || secondary != nil {
                HStack(spacing: 8) {
                    if let action {
                        Button(action.title, action: action.run).buttonStyle(.primaryAction).disabled(action.disabled)
                    }
                    if let secondary {
                        Button(secondary.title, action: secondary.run).buttonStyle(.neutralAction)
                    }
                }
                .padding(.top, command == nil ? Space.s : Space.xs)
            }
            if let hint { Text(hint).font(.footnote).foregroundStyle(.secondary).padding(.top, Space.xxs) }
            if !compact, let docs {
                // Plain text, so it reads as a link under the buttons and not as a third button.
                Link("Learn more", destination: docs).buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
                    .underline().padding(.top, Space.s)
            }
        }
        .frame(maxWidth: compact ? 320 : 440)
        .padding(.horizontal, Space.xl).padding(.vertical, Space.page)
    }

    private var warning: Bool { symbol.hasPrefix("exclamationmark") }

    private var tile: some View {
        let side: CGFloat = compact ? 40 : 56
        let tint: Color = warning ? Status.warningInk : compact ? .secondary : tone.ink
        let fill: Color = warning ? Status.warning.opacity(0.10) : compact ? Color.primary.opacity(0.06) : tone.soft
        return Image(systemName: symbol)
            .font(.system(size: compact ? 17 : 24, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(fill, in: .rect(cornerRadius: compact ? Radius.panel : Radius.card, style: .continuous))
            .accessibilityHidden(true)
    }

    static func search(_ text: String) -> EmptyState {
        EmptyState(symbol: "magnifyingglass", title: String(localized: "No results for “\(text)”"), message: String(localized: "Check the spelling or try another search."),
                   compact: true)
    }
}

struct LoadingState: View {
    let label: String
    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.regular)
            Text(label).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .swapsIn()
    }
}

struct ErrorBanner: View {
    let message: String
    let dismiss: () -> Void
    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "exclamationmark.circle").font(.title3.weight(.medium)).foregroundStyle(Status.errorInk)
            Text(message).font(.callout).lineLimit(2).textSelection(.enabled).help(message)
            Spacer(minLength: 0)
            Button("Dismiss", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).buttonStyle(.borderless).hoverFill()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Space.panel).padding(.vertical, Space.s)
        .errorSurface()
        .background(WorkspaceStyle.content, in: .rect(cornerRadius: Radius.card, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .padding(Space.s)
        .transition(.slide(from: .top))
    }
}

struct Card<Content: View>: View {
    let title: String
    var symbol: String?
    var minHeight: CGFloat = 0
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .frame(minHeight: minHeight, alignment: .topLeading)
        .cardSurface(tinted: false)
    }
}

/// The buttons of a settings group, at its right edge like the values and switches above them.
struct ButtonRow<Buttons: View>: View {
    @ViewBuilder var buttons: Buttons
    var body: some View { HStack(spacing: Space.s) { Spacer(minLength: 0); buttons } }
}
