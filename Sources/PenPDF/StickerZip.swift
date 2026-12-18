import Foundation

//  A small, bounded ZIP reader for sticker packs (.zip, WhatsApp's .wastickers): the central directory, stored and
//  deflated entries (an inflater of its own, so it runs off the device too), CRC-32 checked. Rejected as a whole:
//  no archive, ZIP64, more than `maxEntries` entries, more than `maxTotal` bytes unpacked. Skipped one by one:
//  encrypted entries, other methods, entries over `maxEntryBytes`, data that does not unpack to its size and CRC.
//  Entry names are only read (extension, folder, order), never used as paths: the caller stores what it keeps under
//  names of its own. Foundation only.

enum StickerZip {
    static let maxEntries = 500
    static let maxEntryBytes = 20 * 1024 * 1024
    static let maxTotal = 200 * 1024 * 1024

    enum Failure: Error, Equatable {
        case notZip
        case zip64
        case tooManyEntries
        case tooLarge
    }

    enum Skip: Error, Equatable {
        case encrypted
        case method
        case tooLarge
        case truncated
        case corrupt
    }

    struct Item: Equatable {
        /// The name as stored (only for its extension, folder and order).
        var name: String
        var method: Int
        var flags: Int
        var crc: UInt32
        var compressedSize: Int
        var size: Int
        var localOffset: Int

        var isDirectory: Bool { name.hasSuffix("/") || name.hasSuffix("\\") }
        /// Lower-case extension of the last name component.
        var pathExtension: String {
            let last = components.last ?? ""
            guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return "" }
            return last[last.index(after: dot)...].lowercased()
        }
        /// The name's parts, without empty ones, "." and ".." (both separators).
        var components: [String] {
            name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init).filter { $0 != "." && $0 != ".." }
        }
    }

    struct Archive {
        let data: Data
        /// Files (no directories), in the order of the central directory.
        let items: [Item]

        init(data: Data, maxEntries: Int = StickerZip.maxEntries, maxTotal: Int = StickerZip.maxTotal) throws {
            self.data = data
            let bytes = [UInt8](data)
            guard bytes.count >= 22 else { throw Failure.notZip }
            // The end of central directory record, searched backwards (a comment of up to 64 KiB may follow it).
            var eocd = -1
            var position = bytes.count - 22
            let lowest = max(0, bytes.count - 22 - 65_535)
            while position >= lowest {
                if StickerZip.u32(bytes, position) == 0x0605_4b50 { eocd = position; break }
                position -= 1
            }
            guard eocd >= 0 else { throw Failure.notZip }
            if eocd >= 20, StickerZip.u32(bytes, eocd - 20) == 0x0706_4b50 { throw Failure.zip64 }
            let disk = StickerZip.u16(bytes, eocd + 4), cdDisk = StickerZip.u16(bytes, eocd + 6)
            let count = StickerZip.u16(bytes, eocd + 10)
            let cdSize = StickerZip.u32(bytes, eocd + 12), cdOffset = StickerZip.u32(bytes, eocd + 16)
            if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF { throw Failure.zip64 }
            guard disk == 0, cdDisk == 0 else { throw Failure.notZip }
            guard count <= maxEntries else { throw Failure.tooManyEntries }
            guard Int(cdOffset) + Int(cdSize) <= eocd else { throw Failure.notZip }
            var items: [Item] = []
            var total = 0
            var at = Int(cdOffset)
            for _ in 0..<count {
                guard at + 46 <= bytes.count, StickerZip.u32(bytes, at) == 0x0201_4b50 else { throw Failure.notZip }
                let nameLength = Int(StickerZip.u16(bytes, at + 28))
                let extraLength = Int(StickerZip.u16(bytes, at + 30))
                let commentLength = Int(StickerZip.u16(bytes, at + 32))
                guard at + 46 + nameLength <= bytes.count else { throw Failure.notZip }
                let compressed = StickerZip.u32(bytes, at + 20), size = StickerZip.u32(bytes, at + 24)
                let offset = StickerZip.u32(bytes, at + 42)
                if compressed == 0xFFFF_FFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF { throw Failure.zip64 }
                let name = String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
                let item = Item(name: name, method: Int(StickerZip.u16(bytes, at + 10)), flags: Int(StickerZip.u16(bytes, at + 8)),
                                crc: StickerZip.u32(bytes, at + 16), compressedSize: Int(compressed), size: Int(size),
                                localOffset: Int(offset))
                at += 46 + nameLength + extraLength + commentLength
                guard !item.isDirectory else { continue }
                total += min(item.size, StickerZip.maxEntryBytes + 1)
                guard total <= maxTotal else { throw Failure.tooLarge }
                items.append(item)
            }
            self.items = items
        }

        /// The unpacked bytes of `item`, checked against its size and CRC.
        func extract(_ item: Item, maxBytes: Int = StickerZip.maxEntryBytes) throws -> Data {
            guard item.flags & 1 == 0 else { throw Skip.encrypted }
            guard item.method == 0 || item.method == 8 else { throw Skip.method }
            guard item.size <= maxBytes else { throw Skip.tooLarge }
            let start = item.localOffset
            guard start >= 0, start + 30 <= data.count else { throw Skip.truncated }
            let header = [UInt8](data[(data.startIndex + start)..<(data.startIndex + start + 30)])
            guard StickerZip.u32(header, 0) == 0x0403_4b50 else { throw Skip.corrupt }
            let begin = start + 30 + Int(StickerZip.u16(header, 26)) + Int(StickerZip.u16(header, 28))
            let end = begin + item.compressedSize
            guard begin <= end, end <= data.count else { throw Skip.truncated }
            let raw = [UInt8](data[(data.startIndex + begin)..<(data.startIndex + end)])
            let output: [UInt8]
            if item.method == 0 {
                guard raw.count == item.size else { throw Skip.corrupt }
                output = raw
            } else {
                do {
                    output = try StickerInflate.inflate(raw, maxOutput: item.size)
                } catch {
                    throw Skip.corrupt
                }
            }
            guard output.count == item.size, StickerZip.crc32(output) == item.crc else { throw Skip.corrupt }
            return Data(output)
        }
    }

    static func u16(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        guard at >= 0, at + 2 <= bytes.count else { return 0 }
        return UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8
    }

    static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        guard at >= 0, at + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in bytes { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

/// Raw deflate (RFC 1951), after zlib's "puff": slow but small and exact; output bounded by `maxOutput`.
enum StickerInflate {
    enum Failure: Error { case truncated, invalid, tooLarge }

    private struct Huffman {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int]

        init(lengths: [Int]) throws {
            symbols = [Int](repeating: 0, count: lengths.count)
            for length in lengths { counts[length] += 1 }
            var left = 1
            for length in 1...15 {
                left <<= 1
                left -= counts[length]
                if left < 0 { throw Failure.invalid }
            }
            var offsets = [Int](repeating: 0, count: 16)
            for length in 1..<15 { offsets[length + 1] = offsets[length] + counts[length] }
            for (symbol, length) in lengths.enumerated() where length != 0 {
                symbols[offsets[length]] = symbol
                offsets[length] += 1
            }
        }
    }

    private struct State {
        let input: [UInt8]
        var position = 0
        var buffer: UInt32 = 0
        var count = 0
        var output: [UInt8] = []
        let maxOutput: Int

        mutating func bits(_ needed: Int) throws -> Int {
            var value = buffer
            while count < needed {
                guard position < input.count else { throw Failure.truncated }
                value |= UInt32(input[position]) << UInt32(count)
                position += 1
                count += 8
            }
            buffer = value >> UInt32(needed)
            count -= needed
            return Int(value & ((1 << UInt32(needed)) - 1))
        }

        mutating func decode(_ huffman: Huffman) throws -> Int {
            var code = 0, first = 0, index = 0
            for length in 1...15 {
                code |= try bits(1)
                let count = huffman.counts[length]
                if code - count < first { return huffman.symbols[index + (code - first)] }
                index += count
                first += count
                first <<= 1
                code <<= 1
            }
            throw Failure.invalid
        }
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049,
                                       3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    private static let fixed: (Huffman, Huffman)? = {
        var lengths = [Int](repeating: 8, count: 288)
        for i in 144..<256 { lengths[i] = 9 }
        for i in 256..<280 { lengths[i] = 7 }
        guard let literals = try? Huffman(lengths: lengths), let distances = try? Huffman(lengths: [Int](repeating: 5, count: 30)) else { return nil }
        return (literals, distances)
    }()

    static func inflate(_ input: [UInt8], maxOutput: Int) throws -> [UInt8] {
        var state = State(input: input, maxOutput: maxOutput)
        state.output.reserveCapacity(min(maxOutput, 64 * 1024 * 1024))
        var last = 0
        repeat {
            last = try state.bits(1)
            switch try state.bits(2) {
            case 0: try stored(&state)
            case 1:
                guard let fixed else { throw Failure.invalid }
                try codes(&state, fixed.0, fixed.1)
            case 2: try dynamic(&state)
            default: throw Failure.invalid
            }
        } while last == 0
        return state.output
    }

    private static func stored(_ state: inout State) throws {
        state.buffer = 0
        state.count = 0
        guard state.position + 4 <= state.input.count else { throw Failure.truncated }
        let length = Int(state.input[state.position]) | Int(state.input[state.position + 1]) << 8
        let complement = Int(state.input[state.position + 2]) | Int(state.input[state.position + 3]) << 8
        state.position += 4
        guard length == (~complement & 0xFFFF) else { throw Failure.invalid }
        guard state.position + length <= state.input.count else { throw Failure.truncated }
        guard state.output.count + length <= state.maxOutput else { throw Failure.tooLarge }
        state.output.append(contentsOf: state.input[state.position..<(state.position + length)])
        state.position += length
    }

    private static func dynamic(_ state: inout State) throws {
        let literalCount = try state.bits(5) + 257
        let distanceCount = try state.bits(5) + 1
        let codeCount = try state.bits(4) + 4
        guard literalCount <= 286, distanceCount <= 30 else { throw Failure.invalid }
        let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
        var lengths = [Int](repeating: 0, count: 19)
        for index in 0..<codeCount { lengths[order[index]] = try state.bits(3) }
        let lengthCode = try Huffman(lengths: lengths)
        var all: [Int] = []
        while all.count < literalCount + distanceCount {
            let symbol = try state.decode(lengthCode)
            if symbol < 16 {
                all.append(symbol)
                continue
            }
            var repeated = 0
            var times = 0
            switch symbol {
            case 16:
                guard let previous = all.last else { throw Failure.invalid }
                repeated = previous
                times = 3 + (try state.bits(2))
            case 17: times = 3 + (try state.bits(3))
            default: times = 11 + (try state.bits(7))
            }
            guard all.count + times <= literalCount + distanceCount else { throw Failure.invalid }
            all.append(contentsOf: repeatElement(repeated, count: times))
        }
        guard all[256] != 0 else { throw Failure.invalid }
        let literals = try Huffman(lengths: Array(all[0..<literalCount]))
        let distances = try Huffman(lengths: Array(all[literalCount...]))
        try codes(&state, literals, distances)
    }

    private static func codes(_ state: inout State, _ literals: Huffman, _ distances: Huffman) throws {
        while true {
            let symbol = try state.decode(literals)
            if symbol < 256 {
                guard state.output.count < state.maxOutput else { throw Failure.tooLarge }
                state.output.append(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                let index = symbol - 257
                guard index < 29 else { throw Failure.invalid }
                let length = lengthBase[index] + (try state.bits(lengthExtra[index]))
                let distanceSymbol = try state.decode(distances)
                guard distanceSymbol < 30 else { throw Failure.invalid }
                let distance = distanceBase[distanceSymbol] + (try state.bits(distanceExtra[distanceSymbol]))
                guard distance <= state.output.count else { throw Failure.invalid }
                guard state.output.count + length <= state.maxOutput else { throw Failure.tooLarge }
                let from = state.output.count - distance
                for offset in 0..<length { state.output.append(state.output[from + offset]) }
            }
        }
    }
}

/// A stored zip (no compression: the pictures are compressed already) of a few flat entries, for the packs in Drive.
/// Read back with StickerZip.Archive. No zip64: an archive of 4 GB or more is not made (nil).
enum StickerZipWriter {
    static func stored(_ entries: [(name: String, data: Data)]) -> Data? {
        var out = [UInt8]()
        var central = [UInt8]()
        func u16(_ v: Int, _ into: inout [UInt8]) { into += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: UInt32, _ into: inout [UInt8]) { into += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        for entry in entries {
            let name = Array(entry.name.utf8)
            let bytes = [UInt8](entry.data)
            guard out.count + bytes.count < Int(UInt32.max) - 1_000_000, entries.count < 65_535 else { return nil }
            let crc = StickerZip.crc32(bytes)
            let offset = UInt32(out.count)
            u32(0x0403_4B50, &out); u16(20, &out); u16(0x0800, &out); u16(0, &out); u16(0, &out); u16(0x21, &out)
            u32(crc, &out); u32(UInt32(bytes.count), &out); u32(UInt32(bytes.count), &out); u16(name.count, &out); u16(0, &out)
            out += name
            out += bytes
            u32(0x0201_4B50, &central); u16(20, &central); u16(20, &central); u16(0x0800, &central); u16(0, &central); u16(0, &central)
            u16(0x21, &central); u32(crc, &central); u32(UInt32(bytes.count), &central); u32(UInt32(bytes.count), &central)
            u16(name.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central); u32(0, &central)
            u32(offset, &central)
            central += name
        }
        let start = UInt32(out.count)
        out += central
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(entries.count, &out); u16(entries.count, &out)
        u32(UInt32(central.count), &out); u32(start, &out); u16(0, &out)
        return Data(out)
    }
}
