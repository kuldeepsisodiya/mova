import CoreMedia
import Foundation

/// H.264 as it arrives over AirPlay: NAL units separated by 00 00 01 or 00 00 00 01 start codes.
nonisolated enum AnnexB {
    /// Where each NAL unit's bytes are, without copying them.
    static func units(in bytes: UnsafeRawBufferPointer) -> [Range<Int>] {
        guard let base = bytes.baseAddress else { return [] }
        var units: [Range<Int>] = []
        var start: Int?
        var from = 0, search = 2
        // Look for the 01 that ends a start code, then check for the two zeros before it.
        while search < bytes.count, let hit = memchr(base + search, 1, bytes.count - search) {
            let one = base.distance(to: UnsafeRawPointer(hit))
            search = one + 1
            guard one - 2 >= from, bytes[one - 1] == 0, bytes[one - 2] == 0 else { continue }
            if let start {
                var end = one - 2
                if end > start, bytes[end - 1] == 0 { end -= 1 }
                units.append(start..<end)
            }
            start = one + 1
            from = one + 1
        }
        if let start, start < bytes.count { units.append(start..<bytes.count) }
        return units
    }

    /// The same units as VideoToolbox wants them (AVCC): each after its 4-byte big-endian length.
    static func lengthPrefixed(_ units: [Range<Int>], of data: Data) -> CMBlockBuffer? {
        let size = units.reduce(0) { $0 + $1.count + 4 }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: size,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        var target: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil,
                                          dataPointerOut: &target) == noErr, let target else { return nil }
        data.withUnsafeBytes { bytes in
            var output = UnsafeMutableRawPointer(target)
            for unit in units {
                output.storeBytes(of: UInt32(unit.count).bigEndian, as: UInt32.self)
                memcpy(output + 4, bytes.baseAddress! + unit.lowerBound, unit.count)
                output += unit.count + 4
            }
        }
        return block
    }
}
