import Foundation
import NoodleCore
import Synchronization

/// Pods that wait to start, as `kubectl` prints them. A pod whose image is missing is one of them.
func k8sPods(_ node: String) -> [[String: Any]] {
    let pods = dk(["exec", node, "kubectl", "get", "pods", "--all-namespaces", "--field-selector", "status.phase=Pending", "-o", "json",
                   "--request-timeout=10s"], timeout: 20)
    guard pods.code == 0, let list = try? JSONSerialization.jsonObject(with: Data(pods.out.utf8)) as? [String: Any] else { return [] }
    return list["items"] as? [[String: Any]] ?? []
}

/// Puts images from this Mac into the cluster, so a pod can use one that no registry has.
/// Runs inside the cluster's helper process: an image is copied when it is built, tagged or loaded, and when a pod
/// cannot pull a name that exists here. The copy is `docker save` into the node's own image import.
final class KubernetesImages: @unchecked Sendable {
    private let node: String
    private let work = DispatchQueue(label: "noodle.kubernetes.images")
    private var events: Process?  // used only on the helper's main thread
    private var record = KubernetesImageRecord()  // used only on `work` once started
    /// Names pods wait for: those being looked at, and those a copy cannot help.
    private let asked = Mutex<(pending: Set<String>, useless: Set<String>)>(([], []))

    private enum Reason { case built, named, wanted }

    init(node: String) { self.node = node }

    func start() {
        record = .load()
        follow()
    }

    func stop() { if let events, events.isRunning { events.terminate() } }

    /// Copies the images that waiting pods could not pull and that exist here. `pods` is `kubectl get pods -o json`.
    /// Returns whether a pod may start soon because of it, so the next look should not be far off.
    func supply(_ pods: [[String: Any]]) -> Bool {
        if events?.isRunning != true { follow() }
        let names = Set(Self.missingImages(pods))
        let new = asked.withLock { asked in
            asked.useless.formIntersection(names)
            let new = names.subtracting(asked.pending)
            asked.pending.formUnion(new)
            return new
        }
        for name in new.sorted() {
            work.async { [self] in
                let helps = copy(name, .wanted)
                asked.withLock { asked in
                    asked.pending.remove(name)
                    if helps { asked.useless.remove(name) } else { asked.useless.insert(name) }
                }
            }
        }
        return asked.withLock { !names.subtracting($0.useless).isEmpty }
    }

    static func missingImages(_ pods: [[String: Any]]) -> [String] {
        let waiting: Set = ["ErrImagePull", "ImagePullBackOff", "ErrImageNeverPull"]
        var names = Set<String>()
        for pod in pods {
            let status = pod["status"] as? [String: Any] ?? [:]
            let spec = pod["spec"] as? [String: Any] ?? [:]
            // `Always` asks the registry every time, so a copy would not start the pod.
            let always = Set(["initContainers", "containers"].flatMap { spec[$0] as? [[String: Any]] ?? [] }
                .filter { $0["imagePullPolicy"] as? String == "Always" }.compactMap { $0["name"] as? String })
            for key in ["initContainerStatuses", "containerStatuses"] {
                for container in status[key] as? [[String: Any]] ?? [] {
                    let state = (container["state"] as? [String: Any])?["waiting"] as? [String: Any]
                    if let name = container["name"] as? String, always.contains(name) { continue }
                    if let reason = state?["reason"] as? String, waiting.contains(reason), let image = container["image"] as? String { names.insert(image) }
                }
            }
        }
        return names.sorted()
    }

    /// Follows the engine's image events, then looks at everything copied before: it may have changed while nobody was looking.
    private func follow() {
        guard let docker = which("docker") else { return }
        let pipe = Pipe(), events = Process()
        events.executableURL = URL(fileURLWithPath: docker)
        events.arguments = ["events", "--filter", "type=image", "--filter", "event=build", "--filter", "event=tag", "--filter", "event=load",
                            "--format", "{{.Action}} {{.Actor.Attributes.name}}"]
        events.environment = engineDockerEnvironment
        events.standardInput = FileHandle.nullDevice
        events.standardOutput = pipe
        events.standardError = FileHandle.nullDevice
        guard (try? events.run()) != nil else { return }
        self.events = events
        Thread.detachNewThread { [self] in
            var text = Data()
            while case let more = pipe.fileHandleForReading.availableData, !more.isEmpty {
                text += more
                while let end = text.firstIndex(of: 10) {
                    let event = String(decoding: text[..<end], as: UTF8.self).split(separator: " ", maxSplits: 1).map(String.init)
                    text = Data(text[(end + 1)...])
                    // `docker tag` names the new tag. A build or load names only the first of its tags.
                    if event.count == 2 { work.async { [self] in copy(event[1], event[0] == "tag" ? .named : .built) } }
                }
            }
        }
        work.async { [self] in for name in record.names { copy(name, .named) } }
    }

    /// Copies the image called `name` unless the cluster has it. Returns false when no copy can help a pod that waits for it.
    @discardableResult
    private func copy(_ name: String, _ reason: Reason) -> Bool {
        guard !name.isEmpty else { return false }
        let inspected = dk(["image", "inspect", "--format", "{{.Id}} {{.Architecture}} {{join .RepoTags \" \"}}", name], timeout: 20)
        let parts = inspected.out.split(separator: " ").map(String.init)
        guard inspected.code == 0, parts.count > 2 else { record.forgetProblem(name); return false }
        let (id, architecture, all) = (parts[0], parts[1], Array(parts.dropFirst(2)))
        // Another tag of the same image can be a public name, which the cluster may have in a newer version.
        let named = all.filter { $0 == name || "docker.io/" + $0 == name || "docker.io/library/" + $0 == name }
        var tags = reason == .built || named.isEmpty ? all : named
        switch reason {
        case .built, .named: tags.removeAll { record.copied[$0] == id }
        case .wanted:
            if tags.allSatisfy({ record.problems[$0]?.image == id }) { return false }
            // The cluster itself is asked, because Kubernetes may have removed an earlier copy.
            tags.removeAll { dk(["exec", node, "crictl", "inspecti", "--quiet", $0], timeout: 20).code == 0 }
        }
        guard !tags.isEmpty else { return true }
        let problem: String? = architecture != "arm64" ? "is built for \(architecture), and the cluster runs arm64 images"
            : pipeImage(tags) ? nil : "could not be copied into the cluster; build it again, or run `noodle kubernetes stop` and `start`"
        record.finish(tags, id: id, problem: problem)
        if problem == nil { removeReplaced() }
        record.save()
        return problem == nil
    }

    /// Without this every rebuild would leave its predecessor on the cluster's disk until Kubernetes runs short of space.
    private func removeReplaced() {
        for id in record.replaced {
            let users = dk(["exec", node, "crictl", "ps", "--all", "--quiet", "--image", id], timeout: 20)
            guard users.code == 0, users.out.isEmpty else { continue }
            if dk(["exec", node, "crictl", "rmi", id], timeout: 60).code == 0
                || dk(["exec", node, "crictl", "inspecti", "--quiet", id], timeout: 20).code != 0 { record.replaced.remove(id) }
        }
    }

    /// `docker save TAG… | docker exec -i NODE ctr images import -`, without a shell or a file on disk.
    private func pipeImage(_ tags: [String]) -> Bool {
        guard let docker = which("docker") else { return false }
        let pipe = Pipe()
        let save = Process(), load = Process()
        for (process, arguments) in [(save, ["save"] + tags), (load, ["exec", "-i", node, "ctr", "-n", "k8s.io", "images", "import", "-"])] {
            process.executableURL = URL(fileURLWithPath: docker)
            process.arguments = arguments
            process.environment = engineDockerEnvironment
            process.standardError = FileHandle.nullDevice
        }
        save.standardInput = FileHandle.nullDevice
        save.standardOutput = pipe
        load.standardInput = pipe
        load.standardOutput = FileHandle.nullDevice
        guard (try? load.run()) != nil else { return false }
        guard (try? save.run()) != nil else { load.terminate(); return false }
        try? pipe.fileHandleForReading.close()
        try? pipe.fileHandleForWriting.close()
        let limit = DispatchWorkItem { save.terminate(); load.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 900, execute: limit)
        save.waitUntilExit(); load.waitUntilExit()
        limit.cancel()
        return save.terminationStatus == 0 && load.terminationStatus == 0
    }
}
