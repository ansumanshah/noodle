import Foundation
import NoodleCore
import Testing
@testable import NoodleData

/// S3 and RabbitMQ: addresses, signatures and answers. No server is needed.
@Suite struct BucketTests {
    /// From Amazon's own page of examples for signing requests to S3: "GET Bucket (List Objects)".
    @Test func aListingIsSignedAsAmazonDoes() throws {
        let date = try Date("2013-05-24T00:00:00Z", strategy: .iso8601)
        let signature = AWSSignature(key: "AKIAIOSFODNN7EXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", token: nil, region: "us-east-1", service: "s3")
        let made = signature.sign("GET", query: DataHTTP.query(["prefix": "J", "max-keys": "2"]), host: "examplebucket.s3.amazonaws.com", at: date)
        #expect(made["authorization"]?.hasSuffix("Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7") == true)
    }

    @Test func bucketAddresses() throws {
        let amazon = try DataAddress("s3://AKID:se/cr+et@eu-west-1/photos"), local = try DataAddress("minio://app:practice1@127.0.0.1:9000"), r2 = try DataAddress("s3://k:s@abc.r2.cloudflarestorage.com/site")
        #expect(amazon.kind == .s3 && amazon.host == "s3.eu-west-1.amazonaws.com" && amazon.port == 443 && amazon.database == "photos" && amazon.password == "se/cr+et" && amazon.options["region"] == "eu-west-1")
        #expect(local.port == 9000 && local.encryption == .off && local.database.isEmpty && r2.options["region"] == "auto" && r2.encryption == .verified)
        for wrong in ["s3://photos", "s3://AKID@eu-west-1/photos", "s3://AKID:s@nowhere/photos"] { #expect(throws: DataRefusal.self, "\(wrong)") { try DataAddress(wrong) } }
    }

    @Test func rabbitAddresses() throws {
        let app = try DataAddress("amqp://app:practice@localhost:5672/shop"), hosted = try DataAddress("amqps://app:p@mq.example.test/shop")
        #expect(app.kind == .rabbitmq && app.port == 15672 && app.encryption == .off && hosted.port == 443 && hosted.encryption == .verified)
        #expect(throws: DataRefusal.self) { try DataAddress("rabbitmq://localhost") }
    }

    @Test func aListingBecomesRows() {
        let said = "<?xml version=\"1.0\"?><ListBucketResult><Name>b</Name><IsTruncated>true</IsTruncated><NextContinuationToken>n/1</NextContinuationToken><Contents><Key>photos/a &amp; b.JPG</Key><LastModified>2026-12-01T09:30:00.000Z</LastModified><Size>12</Size><Owner><ID>me</ID></Owner></Contents><Contents><Key>photos/</Key><Size>0</Size></Contents></ListBucketResult>"
        let reply = BucketReply(Data(said.utf8)), files = reply.all("Contents").compactMap(BucketStore.file)
        #expect(reply.isRead && reply.root["IsTruncated"] == "true" && reply.root["NextContinuationToken"] == "n/1" && files.count == 1)
        #expect(files.first?[["key"]] == .text("photos/a & b.JPG") && files.first?[["folder"]] == .text("photos") && files.first?[["file_type"]] == .text("jpg") && files.first?[["bytes"]] == .int(12))
        #expect(!BucketReply(Data("not xml".utf8)).isRead)
    }

    @Test func aQueueHasPlainColumns() {
        let whole = DocumentValue(json: ["name": "mail", "vhost": "/", "messages": 3, "message_stats": ["publish": 9], "node": "rabbit@x"])
        let row = RabbitStore.row(whole, [["name"], ["messages"], ["message_stats", "publish"], ["message_stats", "ack"]])
        #expect(row == .fields([.init(name: "name", value: .text("mail")), .init(name: "messages", value: .int(3)), .init(name: "published", value: .int(9)), .init(name: "acknowledged", value: .int(0))]))
    }
}
