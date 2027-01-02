import SwiftUI

/// Every remembered answer, grouped by folder. Each one can be allowed, asked or refused, or forgotten.
struct ToolRulesView: View {
    @Bindable var rules: ToolRules
    let server: (UUID) -> String?
    let disabled: Bool
    @State private var command = ""
    @State private var problem: String?

    private var places: [(folder: String, rules: [ToolRule])] {
        Dictionary(grouping: rules.rules, by: \.folder).map { ($0.key, $0.value) }
            .sorted { (rank($0.folder), $0.folder) < (rank($1.folder), $1.folder) }
    }

    private func rank(_ folder: String) -> Int { folder == ToolRule.everywhere ? 0 : folder.isEmpty ? 1 : 2 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.page) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("Approvals").font(.title3.weight(.semibold))
                    Text("What chats and Agent may do without asking, and what they may never do. Anything not listed is asked as usual.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(places, id: \.folder) { place in
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text(place.rules[0].place).font(.headline).lineLimit(1).truncationMode(.middle)
                        ForEach(place.rules) { row($0) }
                    }
                    .cardSurface(tinted: false)
                    .transition(.opacity)
                }
                add
            }
            .detailPadding()
        }
        .motion(Motion.standard, value: rules.rules)
    }

    private func row(_ rule: ToolRule) -> some View {
        let answer = Binding(get: { rule.answer }, set: { rules.set($0, rule.action, in: rule.folder) })
        let answers = [ToolRule.Answer.allow, .ask, .never]
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.m) {
                title(rule).frame(minWidth: Self.titleWidth, idealWidth: Self.titleWidth, maxWidth: .infinity, alignment: .leading)
                FilterChips(items: answers, selection: answer, title: Self.word)
                    .accessibilityElement(children: .contain).accessibilityLabel("Answer for \(rule.title(server))")
                forget(rule)
            }
            // Beside the list in a small window: the name on its own line, and the three answers in a menu.
            VStack(alignment: .leading, spacing: Space.xs) {
                title(rule)
                HStack(spacing: Space.m) {
                    MenuPicker(title: rule.title(server), value: Self.word(rule.answer), selection: answer) {
                        ForEach(answers, id: \.self) { Text(Self.word($0)).tag($0) }
                    }
                    Spacer(minLength: 0)
                    forget(rule)
                }
            }
        }
        .disabled(disabled)
    }

    private static var titleWidth: CGFloat { 120 }

    private func title(_ rule: ToolRule) -> some View {
        Text(rule.title(server)).font(rule.isCommand ? .callout.monospaced() : .callout).lineLimit(1).truncationMode(.middle).help(rule.title(server))
    }

    private func forget(_ rule: ToolRule) -> some View {
        Button("Forget \(rule.title(server))", systemImage: "xmark.circle.fill") { rules.remove { $0.id == rule.id } }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Forget this answer")
    }

    private static func word(_ answer: ToolRule.Answer) -> String {
        switch answer {
        case .allow: String(localized: "Allow")
        case .ask: String(localized: "Ask")
        case .never: String(localized: "Never")
        }
    }

    /// Refusing has to be possible before Agent ever tries.
    private var add: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Never let Agent run a command").font(.headline)
            HStack(spacing: Control.gap) {
                TextField("git push", text: $command).textFieldStyle(.roundedBorder).font(.callout.monospaced()).onSubmit(refuse)
                Button("Add", action: refuse).buttonStyle(.neutralAction).disabled(command.allSatisfy(\.isWhitespace))
            }
            Text(problem ?? String(localized: "It covers every folder and wins over Allow. Anything after the command is refused too."))
                .font(.caption).foregroundStyle(problem == nil ? .secondary : Status.errorInk)
        }
        .disabled(disabled)
        .cardSurface(tinted: false)
    }

    private func refuse() {
        guard let words = ToolRule.plainWords(command), !words.isEmpty else {
            problem = String(localized: "Write one plain command, such as git push.")
            return
        }
        rules.set(.never, .command(words), in: ToolRule.everywhere)
        (command, problem) = ("", nil)
    }
}
