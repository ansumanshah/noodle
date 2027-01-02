import SwiftUI

extension Binding {
    /// An alert or dialog binding for an optional: shown while it holds a value, cleared when dismissed.
    /// A sheet takes `.sheet(item:)` instead: here it would be built before the page sees the value, so with nothing.
    func isPresent<Wrapped>() -> Binding<Bool> where Value == Wrapped? {
        self[dynamicMember: \.isPresentFlag]
    }
}

private extension Optional {
    var isPresentFlag: Bool {
        get { self != nil }
        set { if !newValue { self = nil } }
    }
}
