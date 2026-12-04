import Foundation

/// A cell of an endless wall laid out in offset rows (odd rows shifted half a cell to the right).
public struct WallCell: Hashable, Sendable {
    public var row: Int
    public var col: Int
    public init(row: Int, col: Int) { self.row = row; self.col = col }

    /// The six cells touching this one.
    public var neighbours: [WallCell] {
        let shift = row.isMultiple(of: 2) ? -1 : 0
        return [WallCell(row: row, col: col - 1), WallCell(row: row, col: col + 1),
                WallCell(row: row - 1, col: col + shift), WallCell(row: row - 1, col: col + shift + 1),
                WallCell(row: row + 1, col: col + shift), WallCell(row: row + 1, col: col + shift + 1)]
    }
}

/// Hands out titles to the cells of an endless wall as they are first revealed, so a title is never placed twice.
///
/// Titles wait in a queue, deduplicated by every key they carry (e.g. TMDB id and a normalised title) against
/// everything already queued or placed. A cell keeps its title for good, so panning back shows the same thing.
/// Titles enqueued with a `seed` (the key of the title they were recommended from) are preferred for cells
/// that touch that seed, so "more like this" grows next to what inspired it. When the queue is empty, cells
/// stay empty: the caller fetches more, or shows an end state.
public struct WallFeed<Key: Hashable, Item> {
    private struct Pending { var key: Key; var item: Item; var seed: Key? }

    private var queue: [Pending] = []
    private var head = 0
    private var known: Set<Key> = []
    private var placed: [WallCell: Int] = [:]
    private var slots: [(key: Key, item: Item)] = []
    /// How far down the queue to look for a title related to a cell's neighbours.
    public var lookahead = 400

    public init() {}

    public var pendingCount: Int { queue.count - head }
    public var placedCount: Int { slots.count }
    public func contains(_ key: Key) -> Bool { known.contains(key) }
    public func item(at cell: WallCell) -> Item? { placed[cell].map { slots[$0].item } }
    public func key(at cell: WallCell) -> Key? { placed[cell].map { slots[$0].key } }
    public func isAssigned(_ cell: WallCell) -> Bool { placed[cell] != nil }

    /// Queues titles not seen before (by any of their keys; the first key identifies the title). Returns how many were kept.
    /// `interleave` spreads them through what is already waiting instead of appending them at the end.
    @discardableResult
    public mutating func enqueue(_ items: [(keys: [Key], item: Item)], seed: Key? = nil, interleave: Bool = false) -> Int {
        var fresh: [Pending] = []
        for (keys, item) in items {
            guard let primary = keys.first, !keys.contains(where: known.contains) else { continue }
            known.formUnion(keys)
            fresh.append(Pending(key: primary, item: item, seed: seed))
        }
        guard !fresh.isEmpty else { return 0 }
        if interleave && pendingCount > 0 {
            var merged: [Pending] = []
            merged.reserveCapacity(pendingCount + fresh.count)
            var a = queue[head...].makeIterator(), b = fresh.makeIterator()
            while true {
                let x = a.next(), y = b.next()
                if x == nil && y == nil { break }
                if let x { merged.append(x) }
                if let y { merged.append(y) }
            }
            queue = merged
            head = 0
        } else {
            queue += fresh
        }
        return fresh.count
    }

    /// Gives every unassigned cell of `cells` a title, in the order given (put the most important cells first).
    /// Returns how many cells are still empty because the queue ran out.
    @discardableResult
    public mutating func reveal(_ cells: [WallCell]) -> Int {
        var empty = 0
        for cell in cells where placed[cell] == nil {
            guard pendingCount > 0 else { empty += 1; continue }
            let next = takeNext(for: cell)
            placed[cell] = slots.count
            slots.append((next.key, next.item))
        }
        compactIfNeeded()
        return empty
    }

    private mutating func takeNext(for cell: WallCell) -> Pending {
        let around = Set(cell.neighbours.compactMap { key(at: $0) })
        if !around.isEmpty {
            let end = min(queue.count, head + lookahead)
            if let i = (head..<end).first(where: { queue[$0].seed.map(around.contains) ?? false }) {
                // Take it and let the head fill its place: order barely changes and it's O(1).
                let hit = queue[i]
                queue[i] = queue[head]
                head += 1
                return hit
            }
        }
        defer { head += 1 }
        return queue[head]
    }

    private mutating func compactIfNeeded() {
        guard head > 256, head * 2 > queue.count else { return }
        queue.removeFirst(head)
        head = 0
    }
}
