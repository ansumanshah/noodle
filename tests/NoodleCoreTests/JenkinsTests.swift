import Foundation
import Testing
@testable import NoodleRunners

@Suite(.serialized) struct JenkinsTests {
    private final class Stub: URLProtocol {
        nonisolated(unsafe) static var answer: (URLRequest) -> (status: Int, headers: [String: String], body: String) = { _ in (200, [:], "") }
        nonisolated(unsafe) static var asked: [URLRequest] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.asked.append(request)
            let made = Self.answer(request)
            guard sendResponse(status: made.status, headers: made.headers) else { return }
            client?.urlProtocol(self, didLoad: Data(made.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func client(_ status: Int = 200, _ body: String = "", user: String = "", token: String = "") throws -> JenkinsClient {
        Stub.asked = []
        Stub.answer = { _ in (status, [:], body) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return JenkinsClient(try JenkinsServer("127.0.0.1:8080/jenkins/", user: user, token: token), session: URLSession(configuration: configuration))
    }

    @Test func buildsOfFoldersAndBranchesComeNewestFirst() async throws {
        let client = try client(200, #"""
            {"_class":"hudson.model.Hudson","jobs":[
              {"name":"web","builds":[{"number":7,"result":"SUCCESS","timestamp":1000000,"duration":65000,"building":false},{"number":6,"result":"UNSTABLE","timestamp":900000,"duration":1000}]},
              {"name":"team","jobs":[{"name":"api","jobs":[{"name":"feature%2Flogin","builds":[{"number":2,"result":null,"timestamp":2000000,"duration":0,"building":true}]}]}]}]}
            """#, user: "sam", token: "practice")
        let builds = try await client.builds()
        #expect(builds.map(\.name) == ["team / api / feature/login", "web", "web"])
        #expect(builds.map(\.result) == [.running, .passed, .unstable] && builds[1].seconds == 65)
        let asked = try #require(Stub.asked.first)
        #expect(asked.httpMethod == "GET" && asked.urlPath == "/jenkins/api/json")
        #expect(asked.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("sam:practice".utf8).base64EncodedString())
        #expect(client.page(builds[0])?.absoluteString == "http://127.0.0.1:8080/jenkins/job/team/job/api/job/feature%252Flogin/2/")
    }

    @Test func onlyTheEndOfALongLogIsRead() async throws {
        let build = JenkinsBuild(job: ["web"], number: 7, result: .passed, started: .now, seconds: 1), client = try client()
        let log = Data("first line\nsecond line\nFinished: SUCCESS\n".utf8)
        Stub.answer = { request in
            let start = Int(URLComponents(string: request.urlString)?.queryItems?.first?.value ?? "") ?? 0
            return (200, ["X-Text-Size": "\(log.count)"], String(decoding: log.dropFirst(start), as: UTF8.self))
        }
        #expect(try await client.logTail(build, bytes: 25) == "Finished: SUCCESS\n")
        #expect(Stub.asked.map(\.urlString) == ["0", "\(log.count - 25)"].map { "http://127.0.0.1:8080/jenkins/job/web/7/logText/progressiveText?start=\($0)" })
        #expect(try await client.logTail(build) == String(decoding: log, as: UTF8.self))
    }

    @Test func numbersNoBuildCanHaveAreHarmless() async throws {
        let builds = try await client(200, #"{"jobs":[{"name":"a","builds":[{"number":1,"timestamp":-1e300,"duration":0,"building":true},{"number":2,"timestamp":0,"duration":1e300},{"number":3,"timestamp":0,"duration":-5}]}]}"#).builds()
        #expect(builds.count == 3 && builds.allSatisfy { (0...31_536_000).contains($0.seconds) })
    }

    @Test(arguments: [(401, true), (403, true), (404, false), (302, false), (503, false), (500, false)]) func aRefusalSaysWhatHelps(status: Int, signIn: Bool) async throws {
        let client = try client(status)
        await #expect { try await client.builds() } throws: { ($0 as? ServiceProblem)?.needsSignIn == signIn }
    }

    @Test func anotherServerIsNotJenkins() async throws {
        let client = try client(200, "<html>")
        await #expect(throws: ServiceProblem.self) { try await client.builds() }
    }

    @Test func aTokenNeverGoesUnprotectedOverTheInternet() throws {
        for near in ["localhost:8080", "http://build-box:8080", "http://10.0.0.4", "http://172.20.1.1", "http://192.168.1.5", "http://ci.local", "http://[::1]:8080", "https://jenkins.example.com/ci"] {
            #expect(throws: Never.self) { try JenkinsServer(near) }
        }
        for far in ["http://jenkins.example.com", "http://172.40.1.1", "http://8.8.8.8", "http://10.example.com", "http://[2001:db8::1]", "http://134744072", "http://0x8080808", "ftp://ci.local", "https://sam:secret@ci.example.com", ""] {
            #expect(throws: ServiceProblem.self) { try JenkinsServer(far) }
        }
    }
}
