// Bounded ZIP and SHA-256 support for SCJSON PowerPoint interchange.
// Part of scjson, developed by Softoboros Technology Inc. BSD 1-Clause.

import Foundation
import CZlib

struct PptxError: LocalizedError {
    let code: String
    init(_ code: String) { self.code = code }
    var errorDescription: String? { code }
}

enum PptxArchive {
    static let maxFile = 32 << 20
    static let maxExpanded = 128 << 20
    static let maxParts = 4096

    static func file(_ path: String, limit: Int = maxFile) throws -> Data {
        let url = URL(fileURLWithPath: path)
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit else {
            throw PptxError("package-size-limit")
        }
        return try Data(contentsOf: url)
    }

    private static func crc(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(data.count))) }
    }

    private static func unpack(_ source: Data, size: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw PptxError("invalid-package-compression")
        }
        defer { inflateEnd(&stream) }
        var input = source
        var output = Data(count: max(size, 1))
        let outputCount = output.count
        let status = input.withUnsafeMutableBytes { inputBytes in
            output.withUnsafeMutableBytes { outputBytes in
                stream.next_in = inputBytes.bindMemory(to: UInt8.self).baseAddress
                stream.avail_in = UInt32(source.count)
                stream.next_out = outputBytes.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = UInt32(outputCount)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.total_out == size, stream.total_in == source.count else {
            throw PptxError("invalid-package-compression")
        }
        return output.prefix(size)
    }

    static func read(_ data: Data) throws -> [String: Data] {
        guard data.count >= 22, data.count <= maxFile else { throw PptxError("invalid-package-size") }
        let end = stride(from: data.count - 22, through: max(0, data.count - 65557), by: -1).first {
            data.integer($0, 4) == 0x06054b50 && $0 + 22 + data.integer($0 + 20, 2) == data.count
        }
        guard let end, data.integer(end + 4, 4) == 0 else { throw PptxError("invalid-package-directory") }
        let count = data.integer(end + 10, 2)
        var offset = data.integer(end + 16, 4)
        guard count == data.integer(end + 8, 2), count <= maxParts,
              offset + data.integer(end + 12, 4) == end else { throw PptxError("invalid-package-directory") }
        let central = offset
        var expanded = 0
        var result = [String: Data]()
        for _ in 0..<count {
            guard offset + 46 <= end, data.integer(offset, 4) == 0x02014b50 else {
                throw PptxError("invalid-package-directory")
            }
            let flags = data.integer(offset + 8, 2)
            let method = data.integer(offset + 10, 2)
            let compressed = data.integer(offset + 20, 4)
            let size = data.integer(offset + 24, 4)
            let length = data.integer(offset + 28, 2)
            let next = offset + 46 + length + data.integer(offset + 30, 2) + data.integer(offset + 32, 2)
            let local = data.integer(offset + 42, 4)
            guard flags & 1 == 0, (method == 0 || method == 8), next <= end,
                  local + 30 <= central, data.integer(local, 4) == 0x04034b50,
                  data.integer(local + 6, 2) == flags, data.integer(local + 8, 2) == method,
                  data.integer(local + 26, 2) == length, local + 30 + length <= central,
                  data[(local + 30)..<(local + 30 + length)] == data[(offset + 46)..<(offset + 46 + length)],
                  let name = String(data: data[(offset + 46)..<(offset + 46 + length)], encoding: .utf8),
                  !name.hasPrefix("/"), !name.contains("\\"),
                  !name.split(separator: "/").contains(".."), result[name] == nil else {
                throw PptxError("invalid-package-part")
            }
            let start = local + 30 + length + data.integer(local + 28, 2)
            expanded += size
            guard start + compressed <= central, expanded <= maxExpanded else {
                throw PptxError("package-size-limit")
            }
            let source = data.subdata(in: start..<(start + compressed))
            let bytes = method == 0 ? source : try unpack(source, size: size)
            guard bytes.count == size, Int(crc(bytes)) == data.integer(offset + 16, 4) else {
                throw PptxError("invalid-package-checksum")
            }
            result[name] = bytes
            offset = next
        }
        guard offset == end else { throw PptxError("invalid-package-directory") }
        return result
    }

    static func write(_ parts: [String: Data]) throws -> Data {
        guard parts.count <= maxParts, parts.values.reduce(0, { $0 + $1.count }) <= maxFile else {
            throw PptxError("package-size-limit")
        }
        var data = Data()
        var directory = Data()
        for name in parts.keys.sorted() {
            guard let bytes = parts[name] else { continue }
            let filename = Data(name.utf8)
            let offset = data.count
            var metadata = Data()
            metadata.put(20, 2)
            metadata.put(0x800, 2)
            metadata.put(0, 2)
            metadata.put(0x210000, 4)
            metadata.put(Int(crc(bytes)), 4)
            metadata.put(bytes.count, 4)
            metadata.put(bytes.count, 4)
            metadata.put(filename.count, 2)
            metadata.put(0, 2)
            data.put(0x04034b50, 4)
            data.append(metadata)
            data.append(filename)
            data.append(bytes)
            directory.put(0x02014b50, 4)
            directory.put(20, 2)
            directory.append(metadata)
            directory.put(0, 4)
            directory.put(0, 2)
            directory.put(0, 4)
            directory.put(offset, 4)
            directory.append(filename)
        }
        let offset = data.count
        data.append(directory)
        data.put(0x06054b50, 4)
        data.put(0, 4)
        data.put(parts.count, 2)
        data.put(parts.count, 2)
        data.put(directory.count, 4)
        data.put(offset, 4)
        data.put(0, 2)
        guard data.count <= maxFile else { throw PptxError("package-size-limit") }
        return data
    }
}

private extension Data {
    func integer(_ offset: Int, _ width: Int) -> Int {
        (0..<width).reduce(0) { $0 | (Int(self[offset + $1]) << ($1 * 8)) }
    }

    mutating func put(_ value: Int, _ width: Int) {
        for byte in 0..<width { append(UInt8(truncatingIfNeeded: value >> (byte * 8))) }
    }
}

enum PptxDigest {
    private static let constants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    static func sha256(_ source: Data) -> String {
        var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                              0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var message = [UInt8](source)
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        let bits = UInt64(source.count) * 8
        for index in (0..<8).reversed() { message.append(UInt8(truncatingIfNeeded: bits >> (index * 8))) }
        func rotate(_ word: UInt32, _ n: UInt32) -> UInt32 { (word >> n) | (word << (32 - n)) }
        var schedule = [UInt32](repeating: 0, count: 64)
        for offset in stride(from: 0, to: message.count, by: 64) {
            for word in 0..<16 {
                let start = offset + word * 4
                schedule[word] = message[start..<(start + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
            }
            for word in 16..<64 {
                let left = schedule[word - 15], right = schedule[word - 2]
                let small0 = rotate(left, 7) ^ rotate(left, 18) ^ (left >> 3)
                let small1 = rotate(right, 17) ^ rotate(right, 19) ^ (right >> 10)
                schedule[word] = schedule[word - 16] &+ small0 &+ schedule[word - 7] &+ small1
            }
            var work = state
            for word in 0..<64 {
                let a = work[0], b = work[1], c = work[2]
                let e = work[4], f = work[5], g = work[6]
                let big1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
                let choice = (e & f) ^ (~e & g)
                let t1 = work[7] &+ big1 &+ choice &+ constants[word] &+ schedule[word]
                let big0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                work = [t1 &+ big0 &+ majority, a, b, c, work[3] &+ t1, e, f, g]
            }
            for index in state.indices { state[index] = state[index] &+ work[index] }
        }
        return state.map { String(format: "%08X", $0) }.joined()
    }
}
