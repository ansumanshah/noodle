import NoodleData
import SwiftUI
import UniformTypeIdentifiers

/// Connects a database. What Claude will see is said here, before anything is read.
struct DataConnectSheet: View {
    let store: DataStore
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var key = ""
    @State private var problem: String?
    @State private var job: Task<Void, Never>?
    @State private var choosing = false
    @State private var importing = false
    @State var review = ImportedDatabase.Review()
    private var servers: [ImportedDatabase] { review.servers }
    @State private var selection = 0
    @State private var user = ""
    @State private var password = ""
    @State private var places: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Connect a Database").font(.title3.weight(.semibold))
            if servers.indices.contains(selection) {
                if let notice = review.notice {
                    Text(notice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Picker("Database", selection: $selection) {
                    ForEach(servers.indices, id: \.self) { i in Text(verbatim: servers[i].title).tag(i) }
                }
                .disabled(job != nil)
                .onChange(of: selection) { resetLogin() }
                Text("Check the server before signing in. Passwords, tunnels and driver settings aren’t imported.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("User name", text: $user).textFieldStyle(.roundedBorder).disabled(job != nil)
                SecureField("Password", text: $password).textFieldStyle(.roundedBorder).disabled(job != nil)
                Button("Enter an Address") { review = .init(); resetLogin() }.buttonStyle(.textLink).disabled(job != nil)
            } else {
                VStack(alignment: .leading, spacing: Space.xs) {
                    SecureField("Database address", text: $address, prompt: Text("postgres://name:password@host:5432/database")).textFieldStyle(.roundedBorder)
                    Text("Paste a connection string for PostgreSQL, MySQL, MariaDB, SQL Server, ClickHouse, MongoDB, DynamoDB, Elasticsearch, Redis, S3 or RabbitMQ.").font(.caption)
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if address.hasPrefix("dynamodb:") {
                        Text("Charts and questions read whole tables, and AWS charges for that by their size.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: Space.m) {
                        Button("Choose a SQLite File…") { importing = false; choosing = true }
                        Button("Import from DataGrip or DBeaver…") { importing = true; choosing = true }
                    }.buttonStyle(.textLink).font(.callout).disabled(job != nil)
                }
            }
            let notice: LocalizedStringKey = servers.isEmpty
                ? "Noodle saves your login or SQLite file path in Keychain so you can reconnect."
                : "Noodle saves the server address and login in Keychain so you can reconnect."
            Text(notice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let restriction = store.aiRestriction
            if restriction == nil { DataKeyField(hasKey: store.hasKey, key: $key, optional: true) }
            DataPrivacyNote(restriction: restriction)
            if let problem { Text(problem).font(.callout).foregroundStyle(Status.errorInk).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            if !places.isEmpty {
                DataPlacesPicker(names: places) { name in
                    guard let chosen = try? DataAddress(address).choosing(name) else { return }
                    address = chosen.text
                    submit()
                }.disabled(job != nil).transition(.opacity)
            }
            HStack(spacing: Control.gap) {
                if job != nil { ProgressView().controlSize(.small); Text("Reading the tables…").font(.callout).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Button("Cancel") { job?.cancel(); dismiss() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                Button("Connect", action: connect).buttonStyle(.primaryAction).keyboardShortcut(.defaultAction)
                    .disabled((servers.isEmpty ? address.isEmpty : user.isEmpty) || job != nil)
            }
        }
        .padding(Space.page).frame(width: ToolServerMetrics.sheetWidth)
        .motion(Motion.standard, value: problem)
        .motion(Motion.standard, value: places)
        .motion(Motion.standard, value: job == nil)
        .onChange(of: address) { places = [] }
        .onChange(of: user) { places = [] }
        .onChange(of: password) { places = [] }
        .motion(Motion.standard, value: servers.isEmpty)
        .fileImporter(isPresented: $choosing, allowedContentTypes: importing ? [.xml, .json] : [.data]) { result in
            guard case .success(let file) = result else { return }
            guard importing else { address = file.path(percentEncoded: false); connect(); return }
            job = Task {
                defer { job = nil }
                do {
                    let found = try await ImportedDatabase.read(file)
                    try Task.checkCancellation()
                    resetLogin()
                    selection = 0
                    review = found
                } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            }
        }
    }

    private func resetLogin() {
        (address, user, password, problem, places) = ("", "", "", nil, [])
    }

    private func connect() {
        if servers.indices.contains(selection) {
            do { address = try servers[selection].address(user: user, password: password).text }
            catch { problem = error.localizedDescription; return }
        }
        submit()
    }

    private func submit() {
        problem = nil
        job = Task {
            do { try await store.connect(address, key: store.aiRestriction == nil ? key : ""); dismiss() } catch let found as DataPlaces { places = found.names } catch { if !(error is CancellationError) { problem = error.localizedDescription } }
            job = nil
        }
    }
}

/// A server can hold several databases, and only the person knows which one is meant.
struct DataPlacesPicker: View {
    let names: [String]
    let choose: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Which database?").font(.callout).foregroundStyle(.secondary)
            WrapRow(spacing: Control.gap) {
                ForEach(names, id: \.self) { name in Button(name) { choose(name) }.buttonStyle(.neutralAction).accessibilityLabel("Open \(name)") }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Asked for with the first question, not before: the charts work without it.
struct DataKeySheet: View {
    let store: DataStore
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let restriction = store.aiRestriction {
                Text(restriction).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer(minLength: 0)
                    Button("Done") { dismiss() }.buttonStyle(.primaryAction).keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Claude Answers Your Questions").font(.title3.weight(.semibold))
                Text("Claude needs an Anthropic API key. Charts and on-device chat work without one.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                DataKeyField(hasKey: false, key: $key)
                DataPrivacyNote()
                if let problem { Text(problem).font(.callout).foregroundStyle(Status.errorInk).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: Control.gap) {
                    Spacer(minLength: 0)
                    Button("Cancel") { dismiss() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                    Button("Save and Ask") {
                        do { try store.saveKeyAndContinue(key); dismiss() } catch { problem = error.localizedDescription }
                    }.buttonStyle(.primaryAction).keyboardShortcut(.defaultAction).disabled(key.isEmpty)
                }
            }
        }
        .padding(Space.page).frame(width: ToolServerMetrics.sheetWidth)
        .motion(Motion.standard, value: problem)
    }
}

/// The key Tasks uses as well. One that stopped working can be replaced here.
struct DataKeyField: View {
    let hasKey: Bool
    @Binding var key: String
    var optional = false
    @State private var replacing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            if hasKey, !replacing {
                HStack(spacing: Control.gap) {
                    Label("Uses the Anthropic API key in your Keychain", systemImage: "key").font(.callout)
                    Spacer(minLength: 0)
                    Button("Replace…") { replacing = true }.buttonStyle(.textLink)
                }
            } else {
                let title: LocalizedStringKey = optional && !replacing ? "Anthropic API key (optional)" : "Anthropic API key"
                SecureField(title, text: $key, prompt: Text(title)).textFieldStyle(.roundedBorder)
                Text("Noodle saves this key in Keychain for Claude and Tasks. Anthropic charges for each question.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .motion(Motion.standard, value: replacing)
    }
}

struct DataPrivacyNote: View {
    var restriction: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let restriction {
                Label(restriction, systemImage: "building.2").font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                row("eye", String(localized: "Claude sees"), String(localized: "your question, table and column names with their notes and row counts, and a few common values such as plan names or countries."))
                row("eye.slash", String(localized: "Claude never sees"), String(localized: "your rows or the results. Values that look personal, such as email addresses, are left out. Once connected, open Database to read exactly what Claude is told, before you ask anything."))
            }
            row("lock", String(localized: "Read-only."), String(localized: "Noodle never changes your data. It only sends requests that read. PostgreSQL, MySQL, MariaDB, ClickHouse and SQLite are also told to refuse anything else. Every question stops after 20 seconds."))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(padding: Space.m)
    }
    private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        Label { Text("\(Text(title).fontWeight(.semibold)) \(text)").fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(.secondary).frame(width: Space.xl) }
            .font(.callout)
    }
}

/// The connected database: which table holds people, exactly what Claude is given, and a safer login.
struct DataDetailsSheet: View {
    let store: DataStore
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var key = ""
    @State private var problem: String?

    struct SaferLogin { var how: String; var text: String? }

    /// How to get a login that can only read. Nil where the question does not come up.
    static func saferLogin(_ address: DataAddress?, canWrite: Bool?) -> SaferLogin? {
        guard let address, canWrite != false else { return nil }
        let database = address.database, run = String(localized: "Run this in your database, then connect with the new name and password.")
        let isOpen = String(localized: "This server asks nobody for a password, so anyone who reaches it can change the data. That is fine for a test on this Mac. Turn on its login before it holds anything real.")
        switch address.kind {
        case .postgres: return .init(how: run, text: "CREATE ROLE noodle_reader LOGIN PASSWORD 'choose-a-password';\nGRANT pg_read_all_data TO noodle_reader;")
        case .mysql: return .init(how: run, text: "CREATE USER 'noodle_reader'@'%' IDENTIFIED BY 'choose-a-password';\nGRANT SELECT ON `\(database)`.* TO 'noodle_reader'@'%';")
        case .clickhouse: return .init(how: run, text: "CREATE USER noodle_reader IDENTIFIED BY 'choose-a-password';\nGRANT SELECT ON `\(database)`.* TO noodle_reader;")
        case .sqlserver:
            return .init(how: String(localized: "Run this in your database, then connect with the new name and password. On Azure SQL, run the first line in the database master and the rest, without USE, in your own."), text: DataLogins.sqlServer(database))
        case .mongodb:
            // MongoDB's own hosting makes logins on its website only.
            if address.isCluster { return .init(how: String(localized: "In Atlas, open Database Access and add a user with the role Only read any database. Then connect with that name and password.")) }
            guard address.hasLogin else { return .init(how: isOpen) }
            return .init(how: run, text: "db.getSiblingDB('\(address.loginDatabase)').createUser({ user: 'noodle_reader', pwd: 'choose-a-password',\n  roles: [{ role: 'read', db: '\(database.isEmpty ? "your-database" : database)' }] })")
        case .elasticsearch:
            guard address.hasLogin else { return .init(how: isOpen) }
            // OpenSearch does not say what a login may do, and has other commands.
            guard canWrite == true else { return .init(how: run, text: DataLogins.openSearch) }
            return .init(how: run, text: DataLogins.elasticsearch)
        case .dynamodb: return .init(how: String(localized: "In AWS, make an IAM user with only this policy and connect with its access key."), text: DataLogins.dynamo)
        case .redis:
            guard address.hasLogin else { return .init(how: isOpen) }
            return .init(how: run, text: "ACL SETUSER noodle_reader on >choose-a-password ~* +@read +@connection +info +memory|usage")
        case .s3: return .init(how: String(localized: "Make an access key with only this policy and connect with it. In MinIO, add it under Policies."), text: DataLogins.s3)
        case .rabbitmq: return .init(how: String(localized: "Run this on the server, then connect with the new name and password. This login sees every queue and can change none."), text: DataLogins.rabbit)
        case .sqlite: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(store.address?.description ?? store.title).font(.title3.weight(.semibold))
            HStack(spacing: Control.gap) {
                Text("This database is").font(.callout)
                MenuPicker(title: String(localized: "Where it lives"), value: store.place.title, selection: Binding(get: { store.place }, set: { store.setPlace($0) })) {
                    ForEach(DataPlace.allCases) { Text($0.title).tag($0) }
                }
                Spacer(minLength: 0)
            }
            let restriction = store.aiRestriction
            if let schema = store.visibleSchema {
                HStack(spacing: Control.gap) {
                    Text("One row per person is in").font(.callout)
                    MenuPicker(title: String(localized: "Table with people"), value: schema.people ?? String(localized: "No table"),
                               selection: Binding(get: { schema.people ?? "" }, set: { store.setPeople($0) })) {
                        ForEach(schema.tables, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    Spacer(minLength: 0)
                }
                if restriction == nil { DataSharedTables(store: store, schema: schema) }
            }
            if let login = Self.saferLogin(store.address, canWrite: store.canWrite) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("Use a login that can only read").font(.headline)
                    Text(login.how).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let text = login.text {
                        MonospacedBox(text: Text(text), maxHeight: DataMetrics.seenHeight)
                        Button(copied ? "Copied" : "Copy") { copyToPasteboard(text); copied = true }.buttonStyle(.neutralAction).autoReset($copied, to: false)
                    }
                }
            }
            if let restriction { Text(restriction).font(.callout).foregroundStyle(.secondary) }
            else if !store.demo { DataKeyField(hasKey: store.hasKey, key: $key) }
            if let problem { Text(problem).font(.callout).foregroundStyle(Status.errorInk).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: Control.gap) {
                Button("Disconnect") { store.disconnect(); dismiss() }.buttonStyle(.neutralAction).foregroundStyle(Status.errorInk).disabled(store.demo)
                Button("Read Tables Again") { Task { await store.readAgain() } }.buttonStyle(.neutralAction).disabled(store.demo || store.work != nil)
                Spacer(minLength: 0)
                Button(key.isEmpty || restriction != nil ? "Done" : "Save Key", action: done).buttonStyle(.primaryAction).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.page).frame(width: ToolServerMetrics.sheetWidth)
    }

    private func done() {
        do { if !key.isEmpty && store.aiRestriction == nil { try store.saveKey(key) }; dismiss() } catch { problem = error.localizedDescription }
    }
}
