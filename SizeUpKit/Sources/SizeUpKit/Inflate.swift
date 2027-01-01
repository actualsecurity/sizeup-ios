import Foundation
import zlib

/// Unpacks gzip (`window` 31) or bare deflate (-15), never past `limit` bytes. Nil: damaged, cut short, or too big.
func inflated(_ data: Data, window: Int32, limit: Int) -> Data? {
    guard !data.isEmpty, data.count <= Int(Int32.max) else { return nil }
    var stream = z_stream()
    guard inflateInit2_(&stream, window, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
    defer { inflateEnd(&stream) }
    var out = Data(), buffer = [UInt8](repeating: 0, count: 64 * 1024)
    return data.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> Data? in
        stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
        stream.avail_in = uInt(input.count)
        while true {
            let (result, made) = buffer.withUnsafeMutableBufferPointer { room -> (Int32, Int) in
                stream.next_out = room.baseAddress
                stream.avail_out = uInt(room.count)
                let result = inflate(&stream, Z_NO_FLUSH)
                return (result, room.count - Int(stream.avail_out))
            }
            guard result == Z_OK || result == Z_STREAM_END, out.count + made <= limit else { return nil }
            out.append(contentsOf: buffer[0..<made])
            if result == Z_STREAM_END { return out }
            if made == 0, stream.avail_in == 0 { return nil }
        }
    }
}
