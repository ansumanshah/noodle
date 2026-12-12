public extension String {
    /// Text up to the first NUL of a C buffer; `String(cString:)` on an array is deprecated.
    init(cBuffer: [CChar]) {
        self.init(decoding: cBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
