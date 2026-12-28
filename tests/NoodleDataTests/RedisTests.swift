import Foundation
import NIOCore
import NoodleCore
import Testing
@testable import NoodleData

/// Redis: its protocol, how keys become tables, and what an address may be. No server is needed.
@Suite struct RedisTests {
    private static func table(_ keys: [String], _ key: String) -> String { let found = RedisFamilies(keys).place(key); return "\(found.table) \(found.id)" }

    @Test func keysThatLookAlikeAreOneTable() {
        let keys = (1...30).flatMap { ["user:\($0)", "user:\($0):cart", "order:\($0)", "session:\(UUID().uuidString)"] } + ["users:count", "orders:count"]
        #expect(Self.table(keys, "user:7") == "user 7" && Self.table(keys, "user:7:cart") == "user_cart 7" && Self.table(keys, "order:9") == "order 9")
        #expect(Set(keys.map { RedisFamilies(keys).place($0).table }) == ["user", "user_cart", "order", "session", "users", "orders"])
        // One that came after the keys were looked at.
        #expect(Self.table(keys, "user:900:cart") == "user_cart 900" && Self.table(keys, "user:900") == "user 900")
        #expect(Self.table(["42", "43"], "42") == "keys 42")
    }

    /// Names of tables are shown to Claude, so a person's name must not become one.
    @Test func namesOfPeopleAreIDs() {
        let people = ["ann", "bob", "carol"]
        let keys = people.flatMap { ["user:\($0):profile", "user:\($0):cart", "\($0):inbox", "online:\($0)"] } + ["user:dave@example.com:cart", "customer:erin:profile"]
        let tables = Set(keys.map { RedisFamilies(keys).place($0).table })
        #expect(tables.allSatisfy { name in !(people + ["dave", "erin"]).contains { name.contains($0) } }, "\(tables)")
        #expect(tables.isSuperset(of: ["user_profile", "user_cart", "online"]))
    }

    @Test func differentThingsStayApart() {
        let keys = (1...5).flatMap { ["cache:user:\($0)", "cache:page:\($0)", "queue:mail:\($0)"] }
        #expect(Set(keys.map { RedisFamilies(keys).place($0).table }) == ["cache_user", "cache_page", "queue_mail"])
    }

    @Test func anAnswerInPiecesIsReadOnce() throws {
        let whole = "*3\r\n$5\r\nhello\r\n:42\r\n*2\r\n$-1\r\n$0\r\n\r\n-ERR no\r\n+OK\r\n*0\r\n"
        let wanted: [RedisReply] = [.list([.text("hello"), .int(42), .list([.missing, .text("")])]), .refused("ERR no"), .text("OK"), .list([])]
        for size in [1, 2, 7, 500] {
            var decoder = RedisDecoder(), buffer = ByteBuffer(), got: [RedisReply] = [], rest = Substring(whole)
            while !rest.isEmpty {
                buffer.writeString(String(rest.prefix(size)))
                rest = rest.dropFirst(size)
                while let reply = try decoder.next(&buffer) { got.append(reply) }
            }
            #expect(got == wanted, "\(size)")
        }
    }

    @Test(arguments: ["HTTP/1.1 400 Bad Request\r\n", "$99999999999\r\n", ":x\r\n", "\n"]) func anotherKindOfServerIsNotBelieved(_ said: String) {
        var decoder = RedisDecoder(), buffer = ByteBuffer(string: said)
        #expect(throws: RedisDecoder.Nonsense.self) { _ = try decoder.next(&buffer) }
    }

    @Test func textIsReadAsWhatItIs() {
        func value(_ text: String) -> DocumentValue { RedisStore.value(.text(text)) }
        #expect(value("42") == .int(42) && value("-3.50") == .double(-3.5) && value("007") == .text("007") && value("+919800000000") == .text("+919800000000") && value("1e5") == .text("1e5"))
        #expect(value("12345678901234567890") == .text("12345678901234567890") && value("") == .text("") && value("[1,2]") == .other && value("{oops") == .text("{oops"))
        #expect(value(#"{"plan":"pro"}"#) == .fields([.init(name: "plan", value: .text("pro"))]))
    }

    @Test func aNameSaysWhatANumberIs() {
        #expect(RedisStore.value(.text("3.10"), named: "app_version") == .text("3.10") && RedisStore.value(.text("3.10"), named: "price") == .double(3.1))
        #expect(RedisStore.value(.text("1"), named: "is_staff") == .bool(true) && RedisStore.value(.text("1"), named: "stars") == .int(1))
    }

    /// Every cart has other products in it. Those are data, not columns.
    @Test func aHashWithItsOwnFieldsIsCounted() {
        func cart(_ products: [Int]) -> DocumentValue { .fields([.init(name: "_id", value: .int(1))] + products.map { .init(name: "product-\($0)", value: .int(1)) }) }
        let made = RedisStore.withoutLists((0..<20).map { cart([$0 * 2, $0 * 2 + 1]) })
        #expect(made.allSatisfy { $0 == .fields([.init(name: "_id", value: .int(1)), .init(name: "items", value: .int(2))]) })
        let users = (0..<20).map { i in DocumentValue.fields([.init(name: "_id", value: .int(Int64(i))), .init(name: "plan", value: .text("pro"))]) }
        #expect(RedisStore.withoutLists(users) == users)
    }

    @Test func aServerIsAskedOnlyForWhatMatches() {
        #expect(RedisStore.prefix(["user:1", "user:22"]) == "user:" && RedisStore.prefix(["user:1:cart", "user:12:cart"]) == "user:" && RedisStore.prefix(["a", "b"]).isEmpty && RedisStore.prefix([]).isEmpty)
    }

    @Test func addresses() throws {
        let local = try DataAddress("redis://127.0.0.1"), hosted = try DataAddress("rediss://default:p@ss/w@redis.example.test:6380/2")
        #expect(local.kind == .redis && local.port == 6379 && local.database == "0" && local.encryption == .off && !local.hasLogin)
        #expect(try DataAddress("valkey://:secret@localhost:7000").password == "secret")
        #expect(hosted.host == "redis.example.test" && hosted.port == 6380 && hosted.password == "p@ss/w" && hosted.encryption == .verified && !"\(hosted)".contains("p@ss"))
        for wrong in ["redis://:p@redis.example.test", "redis://127.0.0.1/shop", "redis://"] { #expect(throws: DataRefusal.self, "\(wrong)") { try DataAddress(wrong) } }
    }
}
