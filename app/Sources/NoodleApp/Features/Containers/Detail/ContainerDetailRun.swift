import SwiftUI

struct RunTab: View {
    let env: AppEnvironment
    let container: ContainerSummary
    @State var model = RunModel()
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var m = model
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("$").font(.body.monospaced()).unhyphenated().foregroundStyle(.secondary)
                    TextField("Run a command in \(container.name)", text: $m.command)
                        .textFieldStyle(.plain).font(.body.monospaced())
                        .focused($focused)
                        .onSubmit { Task { await model.submit(id: container.id, service: env.service) } }
                        .disabled(!container.isRunning)
                    Button("Run") { Task { await model.submit(id: container.id, service: env.service) } }
                        .keyboardShortcut(.return, modifiers: [])
                        .buttonStyle(.primaryAction)
                        .disabled(!container.isRunning || model.command.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, Space.m).controlSurface()
                VStack(alignment: .leading, spacing: 6) {
                    Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(noShell ? "Open Debug Shell" : "Open Shell", systemImage: "terminal") {
                        ContainerActions.openInTerminal(env: env, id: container.id, debugShell: noShell)
                    }
                    .buttonStyle(.neutralAction).disabled(!container.isRunning)
                }
            }
            .padding(Space.panel)
            Divider()
            if model.runs.isEmpty {
                EmptyState(symbol: "terminal", title: String(localized: "No commands run yet"), message: String(localized: "Try uname -a or ls /."), compact: true)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(model.runs) { run in RunResult(run: run).transition(.slide(from: .top)) }
                    }
                    .padding(Space.panel)
                }
            }
        }
        .onAppear { focused = container.isRunning }
        .motion(Motion.standard, value: model.runs.count)
        .motion(Motion.standard, value: noShell)
    }

    private var noShell: Bool { model.withoutShell == container.id }

    private var hint: LocalizedStringKey {
        if !container.isRunning { return "Start the container to run commands." }
        return noShell
            ? "This container has no shell. A debug shell opens beside it, with its processes and network. Its files are in /proc/1/root, and a change there is a real change to the container."
            : "One-off commands run without a terminal. For an interactive shell:"
    }
}

struct RunResult: View {
    let run: RunModel.Run
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("$ " + run.command).font(.callout.monospaced().weight(.semibold)).unhyphenated()
                Spacer()
                if run.running {
                    ProgressView().controlSize(.regular)
                } else if let code = run.exitCode, code != 0 {
                    Text("exit \(code)").font(.callout).foregroundStyle(Status.errorInk)
                } else if run.failed == nil, run.exitCode == 0 { Image(systemName: "checkmark.circle.fill").foregroundStyle(Status.runningInk) }
            }
            if let f = run.failed {
                Text(f).font(.callout).foregroundStyle(Status.errorInk)
            } else if !run.output.isEmpty {
                Text(run.output.trimmingCharacters(in: .newlines)).font(.callout.monospaced()).unhyphenated()
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Space.m)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: Radius.panel))
    }
}
