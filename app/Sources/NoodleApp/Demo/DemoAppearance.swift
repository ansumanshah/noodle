import SwiftUI

extension View {
    /// The demo in light mode, whatever the Mac uses: `NOODLE_DEMO_LIGHT=1`. Every window of the app needs it.
    func demoAppearance(_ env: AppEnvironment) -> some View {
        preferredColorScheme(env.demo && ProcessInfo.processInfo.environment["NOODLE_DEMO_LIGHT"] == "1" ? .light : nil)
    }
}
