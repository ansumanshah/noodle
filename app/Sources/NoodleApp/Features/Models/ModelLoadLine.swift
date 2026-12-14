import Foundation
import NoodleModels

extension LocalModelLoad {
    /// "Reading weights 6.1 of 9.8 GB", "Reading weights" with no figure, or "Preparing GPU".
    func line(bytes: UInt64?) -> String {
        switch stage {
        case .preparing: return String(localized: "Preparing GPU")
        case .reading:
            guard let fraction, let bytes, bytes > 0 else { return String(localized: "Reading weights") }
            let total = Double(bytes) / 1e9
            let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
            return String(localized: "Reading weights \((total * min(fraction, 1)).formatted(number)) of \(total.formatted(number)) GB")
        }
    }
}
