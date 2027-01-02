import SwiftUI
import AppKit

enum WorkspaceStyle {
    /// Where a new window opens, and the smallest the content lays out in (the widest sidebar, 240 pt, leaves 440 pt of page).
    static let defaultWindowSize = CGSize(width: 1000, height: 800)
    static let minWindowSize = CGSize(width: 680, height: 460)
    static let inspectorWindowWidth: CGFloat = 1040

    /// Neutral, and dark enough that a default button never looks disabled behind its white label.
    static let accent = adaptive(dark: 0.42, light: 0.25)
    static let sidebar = adaptive(dark: 0.066, light: 0.951, warmth: 0.012)
    static let content = adaptive(dark: 0.105, light: 0.991, warmth: 0.006)
    /// A card on the page: a step away from it in both appearances, opaque, so ink contrast is the same on every card.
    static let card = adaptive(dark: 0.145, light: 0.968, warmth: 0.008)

    /// The four mode tones, defined once for light and dark (each pair is light / dark). `base` for icons and fills,
    /// `soft` for washes behind content, `ink` for text and selection on `soft` or on a `base` tint. Pastels: contrast of
    /// ink on soft and on base at 16% is 5.9 to 8.7 in every tone and appearance; light `base` is at least 3.5 on content.
    struct Tone: Sendable {
        let base: Color
        let soft: Color
        let ink: Color
        /// Hairline of a tinted surface.
        var border: Color { base.opacity(0.35) }
    }

    /// Pastels from Catppuccin (MIT): Mocha for dark, Latte deepened for light so icons keep 3:1 on white.
    /// Models: pink.
    static let brand = Tone(base: dynamic(light: 0xc764ad, dark: 0xf5c2e7), soft: dynamic(light: 0xfbecf6, dark: 0x4b4048),
                            ink: dynamic(light: 0x814170, dark: 0xf8d1ed))
    /// Containers: sky.
    static let containers = Tone(base: dynamic(light: 0x038cc3, dark: 0x89dceb), soft: dynamic(light: 0xdff2f9, dark: 0x334549),
                                 ink: dynamic(light: 0x025b7e, dark: 0xa6e5f0))
    /// Runners: green, softer than the saturated system green that Start and "running" use, so a selected tab and
    /// a Start button never read as the same green.
    static let runners = Tone(base: dynamic(light: 0x368825, dark: 0xa6e3a1), soft: dynamic(light: 0xe6f1e3, dark: 0x3a4738),
                              ink: dynamic(light: 0x235818, dark: 0xbceab8))
    /// Databases: lavender, between the sky of Containers and the pink of Models.
    static let databases = Tone(base: dynamic(light: 0x5f6fe8, dark: 0xb4befe), soft: dynamic(light: 0xe9ebfd, dark: 0x3d4058),
                                ink: dynamic(light: 0x3a45a0, dark: 0xccd3ff))
    static let models = brand

    private static func dynamic(light: UInt32, dark: UInt32) -> Color { dynamic(light: light, dark: rgb(dark)) }

    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }

    /// A fixed light shade beside a system colour in dark mode, for `Status`.
    static func dynamic(light: UInt32, dark: NSColor) -> Color {
        let light = rgb(light)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }

    private static func adaptive(dark: CGFloat, light: CGFloat, warmth: CGFloat = 0) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let shade = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: shade, green: shade - warmth / 2, blue: shade - warmth, alpha: 1)
        })
    }
}

extension Route {
    /// One colour per mode: Containers sky (Overview and Machines included), Databases lavender, Runners green, Models pink.
    var tone: WorkspaceStyle.Tone {
        switch self {
        case .overview, .containers, .compose, .images, .volumes, .networks, .builds, .machines, .kubernetes: WorkspaceStyle.containers
        case .runners, .runnerRepos, .runnerJobs, .runnerCaches, .githubRuns, .jenkins, .argo: WorkspaceStyle.runners
        case .data, .tables: WorkspaceStyle.databases
        case .chat, .create, .library, .tools, .tasks, .connections: WorkspaceStyle.models
        }
    }
}

extension EnvironmentValues {
    /// The product colour of the page being shown. `DetailRouter` sets it per route.
    @Entry var productTone: WorkspaceStyle.Tone = WorkspaceStyle.brand
}

extension View {
    /// The inspector: a borderless rounded card that floats over the page.
    func paneCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        return background(WorkspaceStyle.sidebar, in: shape)
            .clipShape(shape)
    }
}

extension View {
    /// The page top. The route's name and a count live in the sidebar, so there is no description strip: only the control
    /// that belongs on it, such as filter chips, which sits flush with the list below.
    func pageSummary(_ detail: String?) -> some View { self }

    /// The same top with a control at the page's left edge, such as filter chips.
    func pageSummary<Control: View>(_ detail: String?, @ViewBuilder control: () -> Control) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.m) {
                // Beside an open detail in a small window the chips scroll instead of running under it.
                ViewThatFits(in: .horizontal) {
                    control().padding(.leading, Space.page)
                    ScrollView(.horizontal) { control().padding(.horizontal, Space.page) }.scrollIndicators(.never)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, Space.s).padding(.bottom, Space.xs)
            self
        }
    }
}
