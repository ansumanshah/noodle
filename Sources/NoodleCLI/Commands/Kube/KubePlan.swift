import Foundation

private typealias KubeObject = [String: Any]

/// Volumes of one pod spec, resolved to the Docker mount source each volumeMount refers to.
private struct KubeVolumes {
    var sources: [String: (String, String)] = [:]
    var volumes: [String: Bool] = [:]
    var readOnlySources = Set<String>()
    var createDirectories = Set<String>()
}

/// Who a container belongs to, plus the ConfigMaps its env can read.
private struct KubeIdentity {
    let name: String
    let owner: String
    let namespace: String
    let maps: [String: KubeObject]
}

func kubePlan(_ documents: [[String: Any]]) throws -> [KubeWorkload] {
    let maps = try kubeConfigMaps(documents)
    var plans: [KubeWorkload] = [], owners = Set<String>()
    for doc in documents {
        let kind = kubeString(doc["kind"])
        guard kind == "Pod" || kind == "Deployment" else { continue }
        let meta = doc["metadata"] as? KubeObject ?? [:]
        let name = try kubeName(meta["name"], "metadata.name")
        let namespace = kubeString(meta["namespace"])
        let owner = "\(kind)/\(namespace)/\(name)"
        guard owners.insert(owner).inserted else { throw CLIError("duplicate Kubernetes resource \(name)") }
        let spec = try kubePodSpec(doc, kind: kind, name: name)
        let volumes = try kubeVolumes(spec, name: name)
        guard let containers = spec["containers"] as? [KubeObject], !containers.isEmpty else { throw CLIError("\(name) requires containers") }
        var plan = KubeWorkload(name: name, owner: owner, containers: [], volumes: volumes.volumes)
        var names = Set<String>()
        for c in containers {
            let body = try kubeContainer(c, spec: spec, volumes: volumes, names: &names,
                                         identity: KubeIdentity(name: name, owner: owner, namespace: namespace, maps: maps))
            plan.containers.append(("\(name)-\(body.name)", body.body))
        }
        plans.append(plan)
    }
    // PVC documents also materialize named volumes when no container mounts them.
    for doc in documents where kubeString(doc["kind"]) == "PersistentVolumeClaim" {
        let meta = doc["metadata"] as? KubeObject ?? [:]
        let name = try kubeName(meta["name"], "PersistentVolumeClaim.metadata.name")
        let spec = doc["spec"] as? KubeObject ?? [:]
        for key in spec.keys.sorted() { err("warning: PersistentVolumeClaim.spec.\(key) ignored; using a local named volume") }
        let owner = "PersistentVolumeClaim/\(kubeString(meta["namespace"]))/\(name)"
        plans.append(KubeWorkload(name: name, owner: owner, containers: [], volumes: [name: false]))
    }
    return plans
}

/// Validates every document and collects ConfigMap data keyed by "namespace|name".
private func kubeConfigMaps(_ documents: [KubeObject]) throws -> [String: KubeObject] {
    var maps: [String: KubeObject] = [:]
    for doc in documents {
        let kind = kubeString(doc["kind"])
        guard ["Pod", "Deployment", "ConfigMap", "PersistentVolumeClaim"].contains(kind) else {
            throw CLIError("unsupported kind: \(kind)")
        }
        kubeFields(doc, ["apiVersion", "kind", "metadata", "spec", "data"], kind)
        let meta = doc["metadata"] as? KubeObject ?? [:]
        kubeFields(meta, ["name", "namespace", "labels", "annotations"], "\(kind).metadata")
        let name = try kubeName(meta["name"], "\(kind).metadata.name")
        if kind == "ConfigMap" {
            kubeFields(doc, ["apiVersion", "kind", "metadata", "data"], kind)
            let key = "\(kubeString(meta["namespace"]))|\(name)"
            guard maps[key] == nil else { throw CLIError("duplicate ConfigMap \(name)") }
            maps[key] = doc["data"] as? KubeObject ?? [:]
        }
    }
    return maps
}

/// The pod spec of a Pod, or the template spec of a single-replica Deployment.
private func kubePodSpec(_ doc: KubeObject, kind: String, name: String) throws -> KubeObject {
    var spec = doc["spec"] as? KubeObject ?? [:]
    if kind == "Deployment" {
        kubeFields(spec, ["replicas", "selector", "template"], "Deployment.spec")
        guard spec["replicas"] == nil || kubeString(spec["replicas"]) == "1" else { throw CLIError("Deployment replicas must be 1") }
        let template = spec["template"] as? KubeObject ?? [:]
        kubeFields(template, ["metadata", "spec"], "Deployment.spec.template")
        kubeFields(template["metadata"] as? KubeObject ?? [:], ["name", "labels", "annotations"], "Deployment.spec.template.metadata")
        spec = template["spec"] as? KubeObject ?? [:]
    }
    kubeFields(spec, ["containers", "volumes", "restartPolicy"], "\(name).spec")
    return spec
}

private func kubeVolumes(_ spec: KubeObject, name: String) throws -> KubeVolumes {
    var result = KubeVolumes()
    for v in spec["volumes"] as? [KubeObject] ?? [] {
        kubeFields(v, ["name", "hostPath", "emptyDir", "persistentVolumeClaim"], "volume")
        let vn = try kubeName(v["name"], "volume.name")
        guard result.sources[vn] == nil else { throw CLIError("duplicate volume \(vn)") }
        guard ["hostPath", "emptyDir", "persistentVolumeClaim"].filter({ v[$0] != nil }).count == 1 else {
            throw CLIError("volume \(vn) requires one supported source")
        }
        if let host = v["hostPath"] as? KubeObject {
            kubeFields(host, ["path", "type"], "hostPath")
            let path = kubeString(host["path"])
            guard path.hasPrefix("/"), !path.contains(":"), !path.contains("\n") else { throw CLIError("hostPath must be absolute without colon or newline") }
            let type = kubeString(host["type"])
            guard ["", "Directory", "DirectoryOrCreate", "File"].contains(type) else { throw CLIError("unsupported hostPath type \(type)") }
            if type == "DirectoryOrCreate" { result.createDirectories.insert(vn) }
            result.sources[vn] = ("bind", path)
        } else if let pvc = v["persistentVolumeClaim"] as? KubeObject {
            kubeFields(pvc, ["claimName", "readOnly"], "persistentVolumeClaim")
            let claim = try kubeName(pvc["claimName"], "claimName")
            result.sources[vn] = ("volume", claim)
            result.volumes[claim] = false
            if kubeString(pvc["readOnly"]) == "true" { result.readOnlySources.insert(vn) }
        } else {
            let empty = v["emptyDir"] as? KubeObject ?? [:]
            guard empty.isEmpty else { throw CLIError("emptyDir options are unsupported") }
            let volume = "\(name)-\(vn)-empty"
            result.sources[vn] = ("volume", volume)
            result.volumes[volume] = true
        }
    }
    return result
}

/// One container to a Docker create body. The name comes back so the caller can reject duplicates.
private func kubeContainer(_ c: KubeObject, spec: KubeObject, volumes: KubeVolumes, names: inout Set<String>,
                           identity: KubeIdentity) throws -> (name: String, body: KubeObject) {
    let (name, owner, namespace) = (identity.name, identity.owner, identity.namespace)
    kubeFields(c, ["name", "image", "env", "envFrom", "ports", "command", "args", "volumeMounts", "workingDir"], "container")
    let cn = try kubeName(c["name"], "container.name")
    guard names.insert(cn).inserted else { throw CLIError("duplicate container \(cn)") }
    guard let image = c["image"] as? String, !image.isEmpty else { throw CLIError("container \(cn) requires image") }
    let values = try kubeEnvironment(c, maps: identity.maps, namespace: namespace)
    let (bindings, exposed) = try kubePorts(c)
    let mounts = try kubeMounts(c, volumes: volumes)
    var host: KubeObject = ["Mounts": mounts, "PortBindings": bindings]
    if let policy = spec["restartPolicy"] as? String {
        guard let policyName = ["Always": "always", "Never": "no", "OnFailure": "on-failure"][policy] else { throw CLIError("invalid restartPolicy") }
        host["RestartPolicy"] = ["Name": policyName]
    }
    var body: KubeObject = [
        "Image": image, "Env": values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }, "ExposedPorts": exposed, "HostConfig": host,
        "Labels": [podLabel: name, kubeOwnerLabel: owner, "dev.noodle.kube.container": cn, "dev.noodle.kube.namespace": namespace]]
    for (yaml, docker) in [("command", "Entrypoint"), ("args", "Cmd")] {
        if let value = c[yaml] {
            guard let list = value as? [String] else { throw CLIError("\(yaml) must be a string array") }
            body[docker] = list
        }
    }
    if c["command"] != nil && c["args"] == nil { body["Cmd"] = [String]() }
    if let directory = c["workingDir"] { body["WorkingDir"] = directory }
    return (cn, body)
}

private func kubeEnvironment(_ c: KubeObject, maps: [String: KubeObject], namespace: String) throws -> [String: String] {
    func config(_ ref: KubeObject) throws -> KubeObject {
        let key = "\(namespace)|\(kubeString(ref["name"]))"
        guard let data = maps[key] else { throw CLIError("ConfigMap \(kubeString(ref["name"])) is missing from the file") }
        return data
    }
    var values: [String: String] = [:]
    for from in c["envFrom"] as? [KubeObject] ?? [] {
        kubeFields(from, ["configMapRef", "prefix"], "envFrom")
        guard let ref = from["configMapRef"] as? KubeObject else { throw CLIError("only ConfigMap envFrom is supported") }
        kubeFields(ref, ["name"], "configMapRef")
        for (key, value) in try config(ref) { values[kubeString(from["prefix"]) + key] = kubeString(value) }
    }
    for e in c["env"] as? [KubeObject] ?? [] {
        kubeFields(e, ["name", "value", "valueFrom"], "env")
        let key = kubeString(e["name"])
        guard !key.isEmpty, !key.contains("=") else { throw CLIError("invalid environment name") }
        if let from = e["valueFrom"] as? KubeObject {
            kubeFields(from, ["configMapKeyRef"], "valueFrom")
            guard let ref = from["configMapKeyRef"] as? KubeObject, let value = try config(ref)[kubeString(ref["key"])] else {
                throw CLIError("only existing ConfigMap keys are supported in valueFrom")
            }
            kubeFields(ref, ["name", "key"], "configMapKeyRef")
            values[key] = kubeString(value)
        } else {
            values[key] = kubeString(e["value"])
        }
    }
    return values
}

private func kubePorts(_ c: KubeObject) throws -> (bindings: [String: [[String: String]]], exposed: KubeObject) {
    var bindings: [String: [[String: String]]] = [:], exposed: KubeObject = [:]
    for port in c["ports"] as? [KubeObject] ?? [] {
        kubeFields(port, ["name", "containerPort", "hostPort", "protocol", "hostIP"], "port")
        guard let number = Int(kubeString(port["containerPort"])), (1...65535).contains(number) else { throw CLIError("invalid containerPort") }
        let proto = kubeString(port["protocol"] ?? "TCP").lowercased()
        guard ["tcp", "udp"].contains(proto) else { throw CLIError("unsupported port protocol \(proto)") }
        let key = "\(number)/\(proto)"
        exposed[key] = [:]
        if let value = port["hostPort"] {
            guard let hp = Int(kubeString(value)), (1...65535).contains(hp) else { throw CLIError("invalid hostPort") }
            bindings[key, default: []].append(["HostPort": String(hp), "HostIp": port["hostIP"] == nil ? "127.0.0.1" : kubeString(port["hostIP"])])
        }
    }
    return (bindings, exposed)
}

private func kubeMounts(_ c: KubeObject, volumes: KubeVolumes) throws -> [KubeObject] {
    var mounts: [KubeObject] = []
    for mount in c["volumeMounts"] as? [KubeObject] ?? [] {
        kubeFields(mount, ["name", "mountPath", "readOnly"], "volumeMount")
        let volumeName = kubeString(mount["name"])
        guard let source = volumes.sources[volumeName] else { throw CLIError("unknown volumeMount") }
        let target = kubeString(mount["mountPath"])
        guard target.hasPrefix("/") else { throw CLIError("mountPath must be absolute") }
        let readOnly = kubeString(mount["readOnly"]) == "true" || volumes.readOnlySources.contains(volumeName)
        var dockerMount: KubeObject = ["Type": source.0, "Source": source.1, "Target": target, "ReadOnly": readOnly]
        if volumes.createDirectories.contains(volumeName) { dockerMount["BindOptions"] = ["CreateMountpoint": true] }
        mounts.append(dockerMount)
    }
    return mounts
}
