import Foundation

//  Large documents (hundreds of pages, sheets with thousands of strokes): rules that keep work per interaction from
//  growing with the whole document. Pure, Foundation only, checked off the device.

/// The strokes of every sheet, found once per state of the ink instead of once per sheet: thumbnails of the page
/// overview each needed a pass over all strokes of the document before (ReaderInkEditor.strokes), so a document of
/// 1000 pages cost 1000 passes while its overview scrolled.
enum ReaderInkBuckets {
    /// For each frame (layout units, sorted from top to bottom as the geometry has them) the indices of the strokes
    /// whose bounds intersect it, in stroke order — the same strokes and order `ReaderInkEditor.strokes(of:intersecting:)`
    /// gives for that frame. A stroke without bounds belongs to no sheet.
    static func build(bounds: [CGRect], frames: [CGRect]) -> [[Int]] {
        var result = Array(repeating: [Int](), count: frames.count)
        guard !frames.isEmpty else { return result }
        let tops = frames.map(\.minY)
        for (index, rect) in bounds.enumerated() {
            guard !rect.isNull, !rect.isInfinite, rect.minY.isFinite, rect.maxY.isFinite else { continue }
            // The first frame that may reach down to the stroke: frames are stacked, so start at the last one whose top
            // lies above the stroke's top and walk on while frames begin above its bottom.
            var low = 0, high = tops.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if tops[mid] <= rect.minY { low = mid } else { high = mid - 1 }
            }
            var sheet = max(0, low - 1)
            while sheet < frames.count, frames[sheet].minY <= rect.maxY {
                if frames[sheet].intersects(rect) { result[sheet].append(index) }
                sheet += 1
            }
        }
        return result
    }
}

/// Writes of the whole ink, one after the other on the storage queue: a write still waiting when a newer one was asked
/// for is skipped — the newer one carries everything it would have written. Nothing newer is ever skipped, and a
/// write that has begun always finishes.
struct ReaderWriteTickets: Sendable {
    private(set) var latest = 0

    /// A ticket for a new write; every earlier one still waiting is superseded.
    mutating func issue() -> Int {
        latest += 1
        return latest
    }

    /// The write with this ticket may be skipped: a newer one is queued behind it.
    func isSuperseded(_ ticket: Int) -> Bool { ticket < latest }
}

/// How many bytes a thumbnail of the reader's page overview costs in its cache.
enum ReaderThumbnailCost {
    /// Thumbnails kept at most (bytes): about 120 thumbnails of 200 × 283 points at 3× scale.
    static let limit = 64 * 1024 * 1024

    static func bytes(width: CGFloat, height: CGFloat, scale: CGFloat) -> Int {
        let w = max(1, Double(width * scale)), h = max(1, Double(height * scale))
        let value = w * h * 4
        return value.isFinite ? Int(min(value, Double(Int.max / 2))) : Int.max / 2
    }
}
