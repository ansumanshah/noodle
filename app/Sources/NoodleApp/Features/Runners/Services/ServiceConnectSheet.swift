import SwiftUI

/// Asks for the address of a service a team already runs, and the token that reads it. It closes only once the service has answered.
struct ServiceConnectSheet: View {
    let title: LocalizedStringKey, example: String, asksName: Bool, hint: LocalizedStringKey
    let connect: (_ address: String, _ user: String, _ token: String) async throws -> Void
    @State private var address: String
    @State private var user: String
    @State private var token = ""
    @State private var problem: String?
    @State private var job: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(title: LocalizedStringKey, example: String, asksName: Bool = false, hint: LocalizedStringKey, address: String = "", user: String = "",
         connect: @escaping (String, String, String) async throws -> Void) {
        self.title = title; self.example = example; self.asksName = asksName; self.hint = hint; self.connect = connect
        _address = State(initialValue: address)
        _user = State(initialValue: user)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(title).font(.title3.weight(.semibold))
            TextField("Address", text: $address, prompt: Text(verbatim: example))
            if asksName { TextField("Name", text: $user, prompt: Text("Your user name")) }
            SecureField("API token", text: $token, prompt: Text("API token"))
            Text(hint)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).font(.callout).foregroundStyle(Status.errorInk).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: Control.gap) {
                if job != nil { ProgressView().controlSize(.small); Text("Connecting…").font(.callout).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Button("Cancel") { job?.cancel(); dismiss() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                Button("Connect", action: start).buttonStyle(.primaryAction).keyboardShortcut(.defaultAction).disabled(address.isEmpty || job != nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(Space.page).frame(width: ToolServerMetrics.sheetWidth)
        .motion(Motion.standard, value: problem)
        .motion(Motion.standard, value: job == nil)
    }

    private func start() {
        problem = nil
        job = Task {
            do { try await connect(address, user, token); dismiss() } catch { if !(error is CancellationError) { problem = error.localizedDescription } }
            job = nil
        }
    }
}
