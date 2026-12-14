import SwiftUI

/// The "Best for this Mac" rows of a library card. Rows with nothing to say are left out.
struct ModelBestSetupView: View {
    let setup: ModelBestSetup

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("Best for this Mac").font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let quant = setup.quant { LabeledContent("Quantization", value: quant) }
            if let split = setup.split { LabeledContent("GPU / CPU", value: split) }
            if let context = setup.context { LabeledContent("Context", value: context) }
            LabeledContent("Speed") {
                Text(verbatim: setup.speed).contentTransition(.numericText())
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .motion(Motion.snappy, value: setup)
        .accessibilityIdentifier("models-best-setup")
    }
}
