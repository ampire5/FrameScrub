import Testing
@testable import FrameScrubCore

@Suite struct GridTests {
    @Test func wholeFilePartitionAndZoomBackPreserveFocus() throws {
        var grid = try #require(LivingGridLayout(duration: 120, focus: 36))
        let cells = grid.cells(capacity: 12, index: nil)
        let expected: [Range<Double>] = (0..<12).map { column in
            let start = Double(column * 10)
            return start..<(start + 10)
        }
        #expect(cells.map(\.range) == expected)
        #expect(grid.selected(in: cells) == 3)
        let zoomed = grid.zoom(to: cells[3])
        #expect(zoomed)
        #expect(grid.range == 12..<92)
        let returned = grid.back()
        #expect(returned)
        #expect(grid.selected(in: grid.cells(capacity: 12, index: nil)) == 3)
        #expect(grid.focus == 36)
    }

    @Test func rulerJumpsKeepScaleAndClampTheViewport() throws {
        var grid = try #require(LivingGridLayout(duration: 120, focus: 0))
        grid.zoom(to: grid.cells(capacity: 12, index: nil)[0])
        grid.center(on: 60)
        #expect(grid.range == 20..<100)
        #expect(grid.focus == 60)
        grid.center(on: 120)
        #expect(grid.range == 40..<120)
        #expect(grid.range.contains(grid.focus))
        grid.center(on: -1)
        #expect(grid.range == 0..<80)
        grid.back()
        #expect(grid.range == 0..<120)
    }

    @Test func overlappingPageMovesOneRowWithoutWrapping() throws {
        var grid = try #require(LivingGridLayout(duration: 120, focus: 5))
        let movedAtRoot = grid.pan(rows: 1, columns: 4, capacity: 12)
        #expect(!movedAtRoot)
        let cell = grid.cells(capacity: 12, index: nil)[0]
        let zoomed = grid.zoom(to: cell)
        #expect(zoomed)
        let forward = grid.pan(rows: 1, columns: 4, capacity: 12)
        #expect(forward)
        #expect(abs(grid.range.lowerBound - (5.0 / 3 + 80.0 / 3)) < 0.00001)
        #expect(grid.range.contains(32))
        let backward = grid.pan(rows: -1, columns: 4, capacity: 12)
        #expect(backward)
        #expect(abs(grid.range.lowerBound - 5.0 / 3) < 0.00001)
        let reachedBeginning = grid.pan(rows: -1, columns: 4, capacity: 12)
        #expect(reachedBeginning)
        #expect(grid.range == 0..<80)
        let movedAtBeginning = grid.pan(rows: -1, columns: 4, capacity: 12)
        #expect(!movedAtBeginning)
    }

    @Test func gradualZoomKeepsPointedTileAcrossDensities() throws {
        for count in [6, 12, 60] {
            var grid = try #require(LivingGridLayout(duration: 90, focus: 0))
            let slot = count - 2
            let cell = grid.cells(capacity: count, index: nil)[slot]
            grid.select(cell.target)
            for _ in 0..<6 {
                let before = grid.range.upperBound - grid.range.lowerBound
                let changed = grid.zoom(to: grid.cells(capacity: count, index: nil)[slot])
                #expect(changed)
                #expect(abs(grid.range.upperBound - grid.range.lowerBound - before / 1.5) < 1e-9)
                #expect(grid.selected(in: grid.cells(capacity: count, index: nil)) == slot)
            }
            for _ in 0..<6 { grid.back() }
            #expect(grid.range == 0..<90)
            #expect(grid.focus == cell.target)
        }
    }

    @Test func threeDistinctVFRFramesWithDuplicateAndNonzeroStart() throws {
        let index = FrameIndex(pts: [102, 102, 103, 180], keyframePTS: [102], timeBase: 0.01, zeroPTS: 100)
        let grid = try #require(LivingGridLayout(duration: 0.85, focus: 0.03))
        let cells = grid.cells(capacity: 12, index: index)
        #expect(cells.count == 3)
        #expect(cells.map(\.target) == [0.02, 0.03, 0.8])
        #expect(cells.allSatisfy { $0.range.contains($0.target) })
        #expect(cells.allSatisfy { !$0.canZoom })
        #expect(grid.selected(in: cells) == 1)
    }

    @Test func programPagesKeepAuthoredIDsAndNeverRepeat() throws {
        let spans = (0..<29).map { LivingGridLayout.Span(id: $0 + 50, range: Double($0 * 3)..<Double($0 * 3 + 2)) }
        var grid = try #require(LivingGridLayout(duration: 95, focus: 1.5, spans: spans))
        let first = grid.cells(capacity: 12, index: nil)
        let movedToSecond = grid.pan(rows: 1, columns: 4, capacity: 12)
        #expect(movedToSecond)
        let next = grid.cells(capacity: 12, index: nil)
        #expect(first.map(\.spanID) == (50..<62).map(Optional.some))
        #expect(next.map(\.spanID) == (62..<74).map(Optional.some))
        #expect(grid.pageInfo(capacity: 12)?.page == 2)
        #expect(grid.pageInfo(capacity: 12)?.count == 3)
        let movedToThird = grid.pan(rows: 1, columns: 4, capacity: 12)
        let movedBeyondEnd = grid.pan(rows: 1, columns: 4, capacity: 12)
        #expect(movedToThird)
        #expect(!movedBeyondEnd)
        #expect(grid.cells(capacity: 12, index: nil).count == 5)
    }
}
