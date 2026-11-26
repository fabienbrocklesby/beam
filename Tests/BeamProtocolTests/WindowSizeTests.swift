import BeamProtocol
import Testing

struct WindowSizeTests {
    // The largest size that can be written is 65535 by 65535, and a terminal
    // keeps eight bytes a cell: 34GB of whichever host took it.
    @Test func noSizeIsBoundedToMoreThanTheLargestGrid() {
        let asked = WindowSize(columns: .max, rows: .max, width: .max, height: .max)
        #expect(asked.bounded == WindowSize(columns: 2000, rows: 1000, width: .max, height: .max))
        #expect(WindowSize.largestColumns == 2000)
        #expect(WindowSize.largestRows == 1000)
    }

    @Test func eachWayIsBoundedApartFromTheOther() {
        let wide = WindowSize(columns: 2001, rows: 24, width: 800, height: 480)
        #expect(wide.bounded == WindowSize(columns: 2000, rows: 24, width: 800, height: 480))
        let tall = WindowSize(columns: 80, rows: 1001, width: 800, height: 480)
        #expect(tall.bounded == WindowSize(columns: 80, rows: 1000, width: 800, height: 480))
    }

    @Test func aSizeWithinTheLargestGridIsLeftAsItIs() {
        let largest = WindowSize(columns: 2000, rows: 1000, width: 8000, height: 6000)
        #expect(largest.bounded == largest)
        let empty = WindowSize(columns: 0, rows: 0, width: 0, height: 0)
        #expect(empty.bounded == empty)
    }
}
