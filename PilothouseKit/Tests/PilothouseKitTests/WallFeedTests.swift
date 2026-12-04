import Foundation
import Testing
@testable import PilothouseKit

@Suite("WallFeed")
struct WallFeedTests {
    func entries(_ ids: [String]) -> [(keys: [String], item: String)] { ids.map { (keys: [$0], item: $0) } }
    func block(rows: ClosedRange<Int>, cols: ClosedRange<Int>) -> [WallCell] {
        rows.flatMap { r in cols.map { WallCell(row: r, col: $0) } }
    }

    @Test func neverPlacesATitleTwice() {
        var feed = WallFeed<String, String>()
        feed.enqueue(entries((0..<500).map { "t\($0)" }))
        // Pan around: overlapping windows, back and forth.
        var shown: [WallCell: String] = [:]
        for (r, c) in [(0, 0), (2, 3), (-3, -4), (0, 0), (5, -2), (2, 3)] {
            let cells = block(rows: r...(r + 4), cols: c...(c + 6))
            feed.reveal(cells)
            for cell in cells { if let i = feed.item(at: cell) { shown[cell] = i } }
        }
        #expect(Set(shown.values).count == shown.count)
        #expect(feed.placedCount == shown.count)
    }

    @Test func cellsKeepTheirTitle() {
        var feed = WallFeed<String, String>()
        feed.enqueue(entries((0..<100).map { "t\($0)" }))
        let cells = block(rows: 0...3, cols: 0...3)
        feed.reveal(cells)
        let before = cells.map { feed.item(at: $0) }
        feed.reveal(block(rows: 2...6, cols: 2...6))
        feed.reveal(cells)
        #expect(cells.map { feed.item(at: $0) } == before)
    }

    @Test func dedupesByAnyKey() {
        var feed = WallFeed<String, String>()
        #expect(feed.enqueue([(keys: ["m1", "dune|2021"], item: "Dune"), (keys: ["m2", "arrival|2016"], item: "Arrival")]) == 2)
        // Same TMDB id, or same title from another source: both dropped.
        #expect(feed.enqueue([(keys: ["m1"], item: "Dune again"), (keys: ["x9", "arrival|2016"], item: "Arrival (library)"),
                              (keys: ["m3"], item: "Her")]) == 1)
        #expect(feed.pendingCount == 3)
        feed.reveal([WallCell(row: 0, col: 0)])
        // Placed titles still count.
        #expect(feed.enqueue(entries(["m1"])) == 0)
    }

    @Test func runsOutInsteadOfRepeating() {
        var feed = WallFeed<String, String>()
        feed.enqueue(entries(["a", "b", "c"]))
        let empty = feed.reveal(block(rows: 0...1, cols: 0...2))
        #expect(empty == 3)
        #expect(feed.placedCount == 3)
        // More titles arrive: the empty cells fill, the others don't change.
        feed.enqueue(entries(["d", "e", "f", "g"]))
        #expect(feed.reveal(block(rows: 0...1, cols: 0...2)) == 0)
        #expect(feed.pendingCount == 1)
    }

    @Test func revealsInTheOrderGiven() {
        var feed = WallFeed<String, String>()
        feed.enqueue(entries(["first", "second"]))
        feed.reveal([WallCell(row: 9, col: 9), WallCell(row: 0, col: 0)])
        #expect(feed.item(at: WallCell(row: 9, col: 9)) == "first")
    }

    @Test func relatedTitlesGoNextToTheirSeed() {
        var feed = WallFeed<String, String>()
        feed.enqueue(entries(["dune"] + (0..<50).map { "filler\($0)" }))
        let seedCell = WallCell(row: 0, col: 0)
        feed.reveal([seedCell])
        feed.enqueue(entries(["arrival", "sicario"]), seed: "dune")
        let far = WallCell(row: 10, col: 10)
        feed.reveal([far])
        #expect(feed.item(at: far) == "filler0")
        let next = WallCell(row: 0, col: 1)
        feed.reveal([next])
        #expect(feed.item(at: next) == "arrival")
        let below = seedCell.neighbours[3]
        feed.reveal([below])
        #expect(feed.item(at: below) == "sicario")
    }

    @Test func interleaveSpreadsNewTitles() {
        var feed = WallFeed<String, String>()
        feed.enqueue(entries(["l1", "l2", "l3"]))
        feed.enqueue(entries(["d1", "d2"]), interleave: true)
        feed.reveal((0..<5).map { WallCell(row: 0, col: $0) })
        #expect((0..<5).compactMap { feed.item(at: WallCell(row: 0, col: $0)) } == ["l1", "d1", "l2", "d2", "l3"])
    }

    @Test func neighboursOfOffsetRows() {
        let even = Set(WallCell(row: 2, col: 5).neighbours)
        #expect(even == [WallCell(row: 2, col: 4), WallCell(row: 2, col: 6), WallCell(row: 1, col: 4), WallCell(row: 1, col: 5),
                         WallCell(row: 3, col: 4), WallCell(row: 3, col: 5)])
        let odd = Set(WallCell(row: 1, col: 5).neighbours)
        #expect(odd == [WallCell(row: 1, col: 4), WallCell(row: 1, col: 6), WallCell(row: 0, col: 5), WallCell(row: 0, col: 6),
                        WallCell(row: 2, col: 5), WallCell(row: 2, col: 6)])
    }

    @Test func largeWallStaysUniqueAfterCompaction() {
        var feed = WallFeed<String, String>()
        feed.enqueue(entries((0..<3000).map { "t\($0)" }))
        var all: [String] = []
        for step in 0..<40 {
            let cells = block(rows: step...(step + 6), cols: (step * 3)...(step * 3 + 10))
            feed.reveal(cells)
            all += cells.compactMap { feed.item(at: $0) }
        }
        let unique = Set(all)
        #expect(unique.count == feed.placedCount)
    }
}
