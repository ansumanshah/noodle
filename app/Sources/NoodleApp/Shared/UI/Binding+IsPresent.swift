import SwiftUI

extension Binding {
    /// An alert, dialog or sheet binding for an optional: shown while it holds a value, cleared when dismissed.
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
