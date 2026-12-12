import Foundation
import NoodleCore

extension LocalModelHuggingFace {
    public struct Reference: Equatable, Sendable {
        public let organization: String
        public let repository: String
        public let quantization: String?

        public init(_ id: String) throws {
            let parts = id.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == "hf.co" else {
                throw Failure("use hf.co/<org>/<repo>[:<quant>] for Hugging Face GGUF weights")
            }
            let tail = parts[2].split(separator: ":", omittingEmptySubsequences: false)
            guard (1...2).contains(tail.count),
                  Self.validName(String(parts[1])), Self.validName(String(tail[0])) else {
                throw Failure("unsafe Hugging Face organization or repository name")
            }
            let quant = tail.count == 2 ? String(tail[1]) : nil
            if let quant {
                guard quant.utf8.count <= 32,
                      matches(quant, #"^[A-Za-z0-9]+(?:[_-][A-Za-z0-9]+)*$"#) else {
                    throw Failure("invalid GGUF quantization token")
                }
            }
            organization = String(parts[1])
            repository = String(tail[0])
            quantization = quant?.uppercased()
        }

        public var id: String {
            "hf.co/\(organization)/\(repository)" + (quantization.map { ":" + $0 } ?? "")
        }

        /// What people read: the repository without its "-GGUF" suffix, then the quant ("gemma-4-E4B-it · Q4_K_M").
        public var displayName: String {
            let base = repository.lowercased().hasSuffix("-gguf") ? String(repository.dropLast(5)) : repository
            return base + (quantization.map { " · " + $0 } ?? "")
        }

        /// A separate namespace and a full digest avoid aliases with local import IDs and case-folding paths.
        public var storageKey: String { Digest.sha256Hex(Data(id.utf8)) }

        public var metadataURL: URL {
            // Both names passed validName (letters, digits, dot, dash, underscore), so the string is always a valid URL.
            guard let url = URL(string: "https://huggingface.co/api/models/\(organization)/\(repository)?blobs=true") else {
                preconditionFailure("validated Hugging Face names always form a URL")
            }
            return url
        }

        private static func validName(_ name: String) -> Bool {
            name.utf8.count <= 96 && !name.contains("..")
                && matches(name, #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#)
        }
    }
}
