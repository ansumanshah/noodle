import Foundation
import NIOCore

/// The alphabet a column's text is saved in.
enum TDSEncoding: Equatable, Sendable {
    case utf16, utf8, page(UInt32)

    /// Five bytes: the language and its flags, then the number of an older kind of order.
    init(_ bytes: inout TDSBytes) throws {
        let (flags, order) = (try bytes.integer(UInt32.self), try bytes.byte())
        self = flags & (1 << 26) != 0 ? .utf8 : .page(order == 0 ? Self.page(language: flags & 0xFFFF) : Self.page(order: order))
    }

    func text(_ buffer: ByteBuffer) -> String {
        switch self {
        case .utf16: return buffer.utf16
        case .utf8: return String(decoding: buffer.readableBytesView, as: UTF8.self)
        case .page(let page):
            // Most text is plain English, which every page writes the same way.
            if buffer.readableBytesView.allSatisfy({ $0 < 0x80 }) { return String(decoding: buffer.readableBytesView, as: UTF8.self) }
            let known = CFStringConvertEncodingToNSStringEncoding(CFStringConvertWindowsCodepageToEncoding(page)), data = Data(buffer.readableBytesView)
            return String(data: data, encoding: .init(rawValue: known)) ?? String(data: data, encoding: .isoLatin1) ?? ""
        }
    }

    static func page(order: Int) -> UInt32 {
        switch order {
        case 30...35: 437
        case 40...49, 55...61: 850
        case 80...98: 1250
        case 104...108: 1251
        case 112...124: 1253
        case 128...130: 1254
        case 136...138: 1255
        case 144...146: 1256
        case 152...160: 1257
        case 192, 193, 200: 932
        case 194, 195, 201: 949
        case 196, 197, 202: 950
        case 198, 199, 203: 936
        case 204...206: 874
        default: 1252
        }
    }

    static func page(language: UInt32) -> UInt32 {
        switch language {
        case 0x0804, 0x1004: return 936
        case 0x0404, 0x0C04, 0x1404: return 950
        // Serbian, Bosnian, Azeri and Uzbek in Cyrillic letters.
        case 0x0C1A, 0x1C1A, 0x201A, 0x082C, 0x0843: return 1251
        default: break
        }
        return switch language & 0x3FF {
        case 0x05, 0x0E, 0x15, 0x18, 0x1A, 0x1B, 0x1C, 0x24, 0x42: 1250
        case 0x02, 0x19, 0x22, 0x23, 0x28, 0x2F, 0x3F, 0x40, 0x44, 0x50, 0x6D, 0x85: 1251
        case 0x08: 1253
        case 0x1F, 0x2C, 0x43: 1254
        case 0x0D: 1255
        case 0x01, 0x20, 0x29, 0x80, 0x8C: 1256
        case 0x25, 0x26, 0x27: 1257
        case 0x2A: 1258
        case 0x1E: 874
        case 0x11: 932
        case 0x12: 949
        default: 1252
        }
    }
}
