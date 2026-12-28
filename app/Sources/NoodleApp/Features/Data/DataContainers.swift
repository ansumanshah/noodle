import Foundation
import NoodleCore
import NoodleData

nonisolated enum DataContainerProblem: LocalizedError {
    case inactive, unavailable

    var errorDescription: String? {
        switch self {
        case .inactive: String(localized: "The original container isn’t running. Start or resume it in Containers, then try again.")
        case .unavailable: String(localized: "The original container no longer uses this port. Connect another database separately to keep the saved login private.")
        }
    }
}

/// A published port can be reused while a tab is open. Check its owner before passing a login to the reader.
nonisolated struct DataContainerBinding: Sendable {
    let id: String?
    let address: DataAddress
    let containers: (@Sendable () async throws -> [ContainerSummary])?

    let denied: @MainActor @Sendable () -> Void

    /// A container can lose the port while the reader waits. Even a failed login
    /// can return database names, so verify the owner before returning either outcome.
    func checked<Value: Sendable>(_ request: @Sendable () async throws -> Value) async throws -> Value {
        try await check()
        let result: Result<Value, any Error>
        do { result = .success(try await request()) }
        catch { result = .failure(error) }
        try await check()
        // A new policy applies to replies too, including errors with database names.
        do { try address.checkAllowed() } catch {
            await denied()
            throw error
        }
        return try result.get()
    }

    private func check() async throws {
        try Task.checkCancellation()
        guard let id, let containers else { return }
        guard let current = try await containers().first(where: { $0.id == id }) else { throw DataContainerProblem.unavailable }
        guard current.state == "running" else { throw DataContainerProblem.inactive }
        guard current.ports.contains(where: {
            $0.type == "tcp" && DataNearby.isHere($0.ip) && $0.publicPort == address.port && DataNearby.ports[$0.privatePort] == address.kind
        }) else { throw DataContainerProblem.unavailable }
        try Task.checkCancellation()
    }
}

extension DataNearby {
    static func find(_ docker: any DockerService) async -> [DataNearby] {
        guard let all = try? await docker.containers() else { return [] }
        var found: [DataNearby] = []
        for container in all where container.state == "running" && !DataSample.isOurs(container) {
            let open = container.ports.compactMap { port in port.type == "tcp" && isHere(port.ip) ? ports[port.privatePort].flatMap { kind in port.publicPort.map { (kind, $0, port.privatePort) } } : nil }
            guard !open.isEmpty, let details = try? await docker.inspect(container.id) else { continue }
            let environment = details.config?.env ?? [], command = (details.config?.entrypoint ?? []) + (details.config?.cmd ?? [])
            // Several services use port 9000, so the settings have to fit too.
            guard let address = open.lazy.compactMap({ address(environment, $0.0, port: $0.1, inside: $0.2, command: command) }).first else { continue }
            found.append(DataNearby(id: container.id, name: container.name, image: container.image, address: address))
        }
        return found.sorted { $0.name < $1.name }
    }
}

/// A small made-up app in a Postgres of its own, to try the page before connecting anything real.
struct DataSample: Sendable {
    static let label = "dev.getnoodle.sample-data", name = "noodle-sample-data", image = "postgres:17-alpine", reader = "sample_reader"
    let api: DockerAPI

    /// Finds or makes the container, fills it with data that ends today, and gives the address of a login that can only read.
    func start(_ tell: @Sendable (String) async -> Void) async throws -> (id: String, address: String) {
        let id: String
        if let known = try await container() {
            id = known.id
            if known.state != "running" { try await api.start(id) }
        } else {
            let escaped = Self.image.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? Self.image
            if try await api.socket.request("GET", "/images/\(escaped)/json", timeout: 15).status != 200 {
                await tell(String(localized: "Downloading Postgres, about 120 MB…"))
                let pulled = try await api.socket.request("POST", "/images/create?fromImage=\(escaped)", timeout: 900)
                if let reason = pulled.status < 300 ? DockerChatAgentContainer.pullError(pulled.body) : DockerSocket.errorMessage(pulled.body) {
                    throw DataRefusal(String(localized: "Postgres could not be downloaded: \(reason)"))
                }
            }
            try Task.checkCancellation()
            let made = try await api.socket.request("POST", "/containers/create?name=\(Self.name)", body: JSONSerialization.data(withJSONObject: Self.createBody(port: Self.freePort())), timeout: 30)
            guard made.status < 300, let new = (try? JSONSerialization.jsonObject(with: made.body) as? [String: Any])?["Id"] as? String else {
                throw HTTPFailure(status: made.status, message: DockerSocket.errorMessage(made.body))
            }
            id = new
            do { try await api.start(id) } catch { try? await api.removeContainer(id); throw error }
        }
        await tell(String(localized: "Making up 2,000 people…"))
        let environment = try await api.inspect(id).config?.env ?? []
        guard let password = Self.password(environment) else { throw DataRefusal(String(localized: "The sample container has no password. Remove \(Self.name) and try again.")) }
        try await fill(id, password: password)
        guard let original = try await container(), original.id == id, let port = original.ports.first(where: { $0.privatePort == 5432 && $0.publicPort != nil })?.publicPort else {
            throw DataRefusal(String(localized: "The sample container has no port on this Mac. Remove \(Self.name) and try again."))
        }
        return (id, "postgres://\(Self.reader):\(password)@127.0.0.1:\(port)/sample")
    }

    private func container() async throws -> ContainerSummary? { try await api.containers().first(where: Self.isOurs) }

    /// By name too: a label also comes with an image, and this container's tables are replaced.
    static func isOurs(_ container: ContainerSummary) -> Bool { container.name == name && container.labels[label] != nil }

    /// Only one `createBody` made. It goes into an address and into SQL.
    static func password(_ environment: [String]) -> String? {
        let found = environment.first { $0.hasPrefix("POSTGRES_PASSWORD=") }?.dropFirst("POSTGRES_PASSWORD=".count)
        return found.flatMap { $0.count == 32 && $0.allSatisfy { "0123456789abcdef".contains($0) } ? String($0) : nil }
    }

    /// Over TCP: the server that sets the database up first listens on its socket only.
    private func fill(_ id: String, password: String) async throws {
        let ready = ["pg_isready", "-q", "-h", "127.0.0.1", "-U", "sample"]
        let end = ContinuousClock.now + .seconds(60)
        while try await api.exec(id, argv: ready, timeout: 10).exitCode != 0 {
            guard ContinuousClock.now < end else { throw DataRefusal(String(localized: "The sample database did not start. Its logs are in Containers, under \(Self.name).")) }
            try await Task.sleep(for: .milliseconds(150))
        }
        let result = try await api.exec(id, argv: ["psql", "-q", "-h", "127.0.0.1", "-U", "sample", "-d", "sample", "-v", "ON_ERROR_STOP=1", "-c", Self.data(password)], timeout: 60)
        guard result.exitCode == 0 else { throw DataRefusal(String(localized: "The sample data could not be made: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))")) }
    }

    /// Only this Mac can reach it. The port is fixed, so the address still works after a restart.
    static func createBody(port: Int) -> [String: Any] {
        ["Image": image, "Labels": [label: ""],
         "Env": ["POSTGRES_USER=sample", "POSTGRES_DB=sample", "POSTGRES_PASSWORD=\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))"],
         "ExposedPorts": ["5432/tcp": [String: String]()],
         "HostConfig": ["PortBindings": ["5432/tcp": [["HostIp": "127.0.0.1", "HostPort": "\(port)"]]], "Memory": 256 << 20,
                        "RestartPolicy": ["Name": "unless-stopped"]] as [String: Any]]
    }

    private static func freePort() throws -> Int {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(listener) }
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) == 0 && getsockname(listener, $0, &size) == 0 } }
        guard bound else { throw DataRefusal(String(localized: "There is no free port on this Mac.")) }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    /// A to-do app: more people join every month, most stop within weeks, and about one in six pays. The same people every time.
    static func data(_ password: String) -> String { """
        drop schema public cascade; create schema public;
        select setseed(0.42);
        create table users (id int primary key, created_at timestamptz not null, country text not null, platform text not null, plan text not null);
        insert into users select i, now() - interval '240 days' * (1 - power(a, 0.7)),
          case when b < 0.34 then 'US' when b < 0.58 then 'IN' when b < 0.72 then 'GB' when b < 0.84 then 'DE' when b < 0.93 then 'BR' else 'JP' end,
          case when c < 0.48 then 'ios' when c < 0.81 then 'android' else 'web' end,
          case when d < 0.83 then 'free' when d < 0.95 then 'monthly' else 'yearly' end
          from (select i, random() a, random() b, random() c, random() d from generate_series(1, 2000) i) made;
        create table events (id bigint generated always as identity primary key, user_id int not null references users, name text not null, created_at timestamptz not null);
        insert into events (user_id, name, created_at) select user_id, name, moment from (
          select u.id user_id, case when random() < 0.7 then 'task_done' else 'list_shared' end name, day + interval '10 hours' * random() moment
          from users u cross join lateral generate_series(u.created_at, now(), interval '1 day') day
          where random() < case when u.plan <> 'free' or u.id % 5 = 0 then 0.42 else 0.05 end + 0.4 * exp(-extract(epoch from day - u.created_at) / 86400 / 12)) made where moment <= now();
        create table payments (id bigint generated always as identity primary key, user_id int not null references users, amount_cents int not null, currency text not null, status text not null, created_at timestamptz not null);
        insert into payments (user_id, amount_cents, currency, status, created_at)
          select u.id, case u.plan when 'monthly' then 900 else 7900 end, 'USD', case when random() < 0.95 then 'succeeded' else 'failed' end, moment
          from users u cross join lateral generate_series(u.created_at + interval '7 days', now(), case u.plan when 'monthly' then interval '1 month' else interval '1 year' end) moment where u.plan <> 'free';
        create index on events (user_id, created_at); create index on payments (user_id, created_at);
        do $$ begin if not exists (select from pg_roles where rolname = '\(reader)') then create role \(reader) login; end if; end $$;
        alter role \(reader) password '\(password)'; grant pg_read_all_data to \(reader);
        analyze;
        """ }
}
