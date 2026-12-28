import Foundation
import NIOCore

/// The two messages that open a line: what each side can do, then who is asking.
enum TDSLogin {
    enum Encryption: UInt8 { case off = 0, on = 1, notSupported = 2, required = 3 }

    /// PRELOGIN: the version, then whether to encrypt.
    static func hello(_ encryption: Encryption) -> ByteBuffer {
        let options: [(UInt8, [UInt8])] = [(0x00, [0, 0, 0, 0, 0, 0]), (0x01, [encryption.rawValue]), (0x02, [0]), (0x03, [0, 0, 0, 0]), (0x04, [0])]
        var (made, offset) = (ByteBuffer(), options.count * 5 + 1)
        for (option, data) in options {
            made.writeInteger(option)
            made.writeInteger(UInt16(offset))
            made.writeInteger(UInt16(data.count))
            offset += data.count
        }
        made.writeInteger(UInt8(0xFF))
        for (_, data) in options { made.writeBytes(data) }
        return made
    }

    /// What the server answered about encryption.
    static func encryption(_ answer: ByteBuffer) throws -> Encryption {
        var at = answer.readerIndex
        while let option = answer.getInteger(at: at, as: UInt8.self), option != 0xFF {
            guard let offset = answer.getInteger(at: at + 1, as: UInt16.self), let length = answer.getInteger(at: at + 3, as: UInt16.self) else { break }
            if option == 0x01 {
                guard length >= 1, let value = answer.getInteger(at: answer.readerIndex + Int(offset), as: UInt8.self), let found = Encryption(rawValue: value) else { break }
                return found
            }
            at += 5
        }
        throw TDSProblem.nonsense
    }

    /// LOGIN7 with a SQL login. It says that this line only reads, which a server with readable copies uses to choose one.
    static func login(user: String, password: String, server: String, database: String) throws -> ByteBuffer {
        guard [user, password, server, database].allSatisfy({ $0.utf16.count <= 128 }) else {
            throw DataRefusal(String(localized: "SQL Server takes at most 128 characters for a name, a password or a database."))
        }
        let fixed = 94
        var (places, data) = (ByteBuffer(), ByteBuffer())
        func place(_ count: Int) { places.writeMultipleIntegers(UInt16(fixed + data.readableBytes), UInt16(count), endianness: .little) }
        func text(_ text: String) { place(text.utf16.count); data.writeUTF16(text) }
        text("")
        text(user)
        place(password.utf16.count)
        data.writeBytes(hidden(password))
        text("Noodle")
        text(server)
        // Points at where the list of extras begins, which is written last.
        place(4)
        let pointer = data.writerIndex
        data.writeInteger(UInt32(0))
        text("Noodle")
        text("")
        text(database)
        places.writeBytes([0, 0, 0, 0, 0, 0])
        for _ in 0..<3 { place(0) }
        places.writeInteger(UInt32(0))
        data.setInteger(UInt32(fixed + data.readableBytes), at: pointer, endianness: .little)
        // The one extra: text saved as UTF-8 may come as UTF-8.
        data.writeInteger(UInt8(0x0A))
        data.writeInteger(UInt32(1), endianness: .little)
        data.writeBytes([0x01, 0xFF])

        var made = ByteBuffer()
        made.writeMultipleIntegers(UInt32(fixed + data.readableBytes), UInt32(0x7400_0004), UInt32(TDSPacket.firstSize), UInt32(0), UInt32(0), UInt32(0), endianness: .little)
        // The usual settings of ODBC, read-only, with extras.
        made.writeBytes([0xE0, 0x03, 0x20, 0x18])
        made.writeMultipleIntegers(Int32(0), UInt32(0x0409), endianness: .little)
        made.writeBuffer(&places)
        made.writeBuffer(&data)
        return made
    }

    /// Not a secret: the protocol only shuffles the password. Encryption is what protects it.
    static func hidden(_ password: String) -> [UInt8] {
        password.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }.map { ($0 << 4 | $0 >> 4) ^ 0xA5 }
    }
}
