import Foundation
import Testing
@testable import NoodleCore

@Suite struct ModelLANCATests {
    /// Signs a leaf for `names` straight with the authority key, so openssl, not the issuer's own checks, must refuse it.
    private func forge(_ ca: ModelLANCA, names: [String], in dir: URL) throws -> URL {
        let cnf = dir.appendingPathComponent("f.cnf"), key = dir.appendingPathComponent("f.key"), csr = dir.appendingPathComponent("f.csr")
        let cert = dir.appendingPathComponent("f.pem")
        try ModelLANCA.leafConfig(names: names).write(to: cnf, atomically: true, encoding: .utf8)
        try LocalCA.run([LocalCA.openssl, "req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                         "-config", cnf.path, "-keyout", key.path, "-out", csr.path])
        try LocalCA.run([LocalCA.openssl, "x509", "-req", "-in", csr.path, "-CA", ca.certificate.path, "-CAkey", ca.key.path,
                         "-CAserial", dir.appendingPathComponent("s").path, "-CAcreateserial", "-extfile", cnf.path, "-extensions", "ext", "-out", cert.path])
        return cert
    }

    @Test func authorityVouchesOnlyForThisMacAndPrivateAddresses() throws {
        let dir = try scratchDir("lanca"); defer { try? FileManager.default.removeItem(at: dir) }
        let ca = ModelLANCA(root: dir, host: "test-mac.local")
        _ = try ca.identityBundle(ip: "192.168.1.20")
        #expect(ca.verifies(ca.leafCertificate))
        let work = try scratchDir("lanca-forged"); defer { try? FileManager.default.removeItem(at: work) }
        #expect(ca.verifies(try forge(ca, names: ["test-mac.local", "10.1.2.3", "172.31.0.9"], in: work)))
        for names in [["other-mac.local"], ["evil.com"], ["test-mac.local", "8.8.8.8"], ["172.32.0.1"], ["127.0.0.1"], ["noodle.local"]] {
            #expect(!ca.verifies(try forge(ca, names: names, in: work)), "\(names)")
        }
    }

    @Test func leafFollowsTheAddressAndTheNameChangeNeedsANewAuthority() throws {
        let dir = try scratchDir("lanca"); defer { try? FileManager.default.removeItem(at: dir) }
        let ca = ModelLANCA(root: dir, host: "test-mac.local")
        let first = try ca.identityBundle(ip: "192.168.1.20")
        #expect(!first.newAuthority)
        let ca1 = try Data(contentsOf: ca.certificate)
        #expect(try ca.identityBundle(ip: "192.168.1.20").bundle == first.bundle)
        let moved = try ca.identityBundle(ip: "10.0.0.7")
        #expect(moved.bundle != first.bundle)
        #expect(try Data(contentsOf: ca.certificate) == ca1)
        let renamed = ModelLANCA(root: dir, host: "new-name.local")
        #expect(try renamed.identityBundle(ip: nil).newAuthority)
        #expect(try Data(contentsOf: ca.certificate) != ca1)
        let mode = try FileManager.default.attributesOfItem(atPath: ca.directory.appendingPathComponent("ca.key").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        // Never beside the localhost or noodle.local authorities.
        #expect(ca.directory.lastPathComponent == "model-lan")
    }

    @Test func refusesNamesAndAddressesItWillNotCertify() throws {
        let dir = try scratchDir("lanca"); defer { try? FileManager.default.removeItem(at: dir) }
        for host in ["evil.com", "a.b.local", "Mac.local", "-x.local", "x.localhost", ".local"] {
            #expect(throws: (any Error).self) { try ModelLANCA(root: dir, host: host).identityBundle(ip: nil) }
        }
        for ip in ["8.8.8.8", "127.0.0.1", "172.15.0.1", "192.169.0.1", "010.0.0.1", "10.0.0"] {
            #expect(throws: (any Error).self) { try ModelLANCA(root: dir, host: "m.local").identityBundle(ip: ip) }
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("tls").path))
    }

    @Test func longestNameWorksAndAFailedRunDoesNotBlockTheNextOne() throws {
        let dir = try scratchDir("lanca"); defer { try? FileManager.default.removeItem(at: dir) }
        let host = String(repeating: "a", count: 63) + ".local"
        let ca = ModelLANCA(root: dir, host: host)
        let tls = dir.appendingPathComponent("tls", isDirectory: true)
        try FileManager.default.createDirectory(at: tls, withIntermediateDirectories: true)
        chmod(tls.path, 0o500)  // the private work folder cannot be made
        #expect(throws: (any Error).self) { try ca.identityBundle(ip: "192.168.1.20") }
        chmod(tls.path, 0o700)
        #expect(!FileManager.default.fileExists(atPath: ca.directory.appendingPathComponent("ca.key").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: tls.path).isEmpty)
        _ = try ca.identityBundle(ip: "192.168.1.20")
        #expect(ca.verifies(ca.leafCertificate))
    }
}
