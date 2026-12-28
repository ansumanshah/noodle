import Foundation

extension FileHandle {
    /// The next piece of a file or pipe, or nil at the end. Use it in loops: `read(upToCount:)` alone keeps every
    /// piece until the surrounding work ends, so a loop over a 5 GB download holds 5 GB of memory.
    public func nextPiece(_ size: Int) throws -> Data? {
        let piece = try autoreleasepool { try read(upToCount: size) }
        return piece?.isEmpty == false ? piece : nil
    }
}
