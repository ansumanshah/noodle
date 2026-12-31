import Foundation
import Testing

/// Mistakes that pass every debug test and break only the optimized app.
@Suite struct OptimizedBuildRuleTests {
    /// A group's task that returns a tuple from its catch loses every answer when optimized (swiftlang/swift#93118).
    @Test func groupTasksReturnTuplesOutsideTheCatch() throws {
        let app = AppSources.swiftFiles
        let engine = AppSources.root.appendingPathComponent("../../../Sources").standardizedFileURL
        let rest = (FileManager.default.enumerator(at: engine, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
        #expect(!app.isEmpty && !rest.isEmpty)
        let offenders = try (app + rest).filter { Self.losesAnswers(try String(contentsOf: $0, encoding: .utf8)) }
        #expect(offenders.isEmpty, "Return the tuple once, after the do/catch: \(offenders.map(\.lastPathComponent))")
        #expect(Self.losesAnswers("group.addTask { do { return (a, try await b()) } catch { return (a, nil) } }"))
        #expect(!Self.losesAnswers("group.addTask { do { x = try await b() } catch { x = nil }; return (a, x) }"))
    }

    private static func losesAnswers(_ source: String) -> Bool {
        source.ranges(of: /addTask\b[^{\n]*\{/).contains { found in
            var depth = 1
            let body = source[found.upperBound...].prefix { character in
                if character == "{" { depth += 1 } else if character == "}" { depth -= 1 }
                return depth > 0
            }
            return body.contains(/catch[^{]*\{[^}]*\breturn \(/)
        }
    }
}
