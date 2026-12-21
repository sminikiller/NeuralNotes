import XCTest
@testable import NeuralNotesCore

final class SelectionArrangementTests: XCTestCase {
    func testClipsFitBetweenHeaderPictureAndHandwritingEvenWhenGridWouldMissTheGap() {
        let area = CGRect(x: 24, y: 48, width: 720, height: 928)
        let size = CGSize(width: 520, height: 206)
        let ink = CGRect(x: 54, y: 818, width: 638, height: 132)
        var frames = [ink, CGRect(x: 48, y: 96, width: 160, height: 90),
                      CGRect(x: 224, y: 118, width: 480, height: 30)]
        for _ in 0..<2 {
            let frame = CGRect(origin: PagePlacement.origin(for: size, in: area, avoiding: frames), size: size)
            XCTAssertTrue(area.contains(frame))
            XCTAssertTrue(frames.allSatisfy { !frame.insetBy(dx: -4, dy: -4).intersects($0) })
            frames.append(frame)
        }
    }

    func testPlacementUsesSideGapAndKeepsCroppedOrOversizedRequestsAnchored() {
        let area = CGRect(x: 400, y: 500, width: 300, height: 160)
        let left = CGRect(x: 400, y: 500, width: 54, height: 160)
        let right = CGRect(x: 550, y: 500, width: 150, height: 160)
        let size = CGSize(width: 80, height: 156)
        let origin = PagePlacement.origin(for: size, in: area, near: .zero, avoiding: [right, left])
        let frame = CGRect(origin: origin, size: size)
        XCTAssertTrue(area.contains(frame))
        XCTAssertFalse(frame.intersects(left)); XCTAssertFalse(frame.intersects(right))
        let filled = PagePlacement.origin(for: size, in: area, near: CGPoint(x: 900, y: 950), avoiding: [area])
        XCTAssertTrue(area.contains(CGRect(origin: filled, size: size)))
        XCTAssertEqual(PagePlacement.origin(for: CGSize(width: 320, height: 200), in: area,
                                            avoiding: [area]), area.origin)
    }

    func testAllAlignmentsAndEqualDimensionsPreserveIDs() {
        let a = UUID(), b = UUID(), source = [a: SnapRect(x: 20, y: 30, width: 40, height: 60), b: .init(x: 120, y: 180, width: 80, height: 20)]
        for action in SelectionArrangement.allCases where action.minimumCount == 2 {
            let result = action.applying(source), first = result[a]!, second = result[b]!
            XCTAssertEqual(Set(result.keys), Set(source.keys)); XCTAssertTrue(result.values.allSatisfy(\.valid))
            switch action {
            case .left: XCTAssertEqual(first.x, second.x)
            case .center: XCTAssertEqual(first.midX, second.midX)
            case .right: XCTAssertEqual(first.maxX, second.maxX)
            case .top: XCTAssertEqual(first.y, second.y)
            case .middle: XCTAssertEqual(first.midY, second.midY)
            case .bottom: XCTAssertEqual(first.maxY, second.maxY)
            case .width: XCTAssertEqual(first.width, second.width)
            case .height: XCTAssertEqual(first.height, second.height)
            default: break
            }
        }
    }
    func testDistributionKeepsOuterPositionsAndEqualGapsWithMixedSizes() {
        let a = UUID(), b = UUID(), c = UUID()
        let source = [a: SnapRect(x: 20, y: 10, width: 40, height: 20), b: .init(x: 83, y: 60, width: 60, height: 40), c: .init(x: 220, y: 210, width: 80, height: 60)]
        let horizontal = SelectionArrangement.horizontal.applying(source)
        XCTAssertEqual(horizontal[a]?.x, 20); XCTAssertEqual(horizontal[c]?.maxX, 300)
        XCTAssertEqual(horizontal[b]!.x - horizontal[a]!.maxX, horizontal[c]!.x - horizontal[b]!.maxX)
        let vertical = SelectionArrangement.vertical.applying(source)
        XCTAssertEqual(vertical[a]?.y, 10); XCTAssertEqual(vertical[c]?.maxY, 270)
        XCTAssertEqual(vertical[b]!.y - vertical[a]!.maxY, vertical[c]!.y - vertical[b]!.maxY)
        XCTAssertEqual(SelectionArrangement.horizontal.applying([a: source[a]!, b: source[b]!]), [a: source[a]!, b: source[b]!])
    }
    func testDistributionKeepsFirstAndLastFixedEvenWithAnOverlappingWideObject() {
        let a = UUID(), b = UUID(), c = UUID()
        let source = [a: SnapRect(x: 0, y: 0, width: 500, height: 50), b: .init(x: 100, y: 0, width: 10, height: 50), c: .init(x: 200, y: 0, width: 10, height: 50)]
        let arranged = SelectionArrangement.horizontal.applying(source)
        XCTAssertEqual(arranged[a], source[a]); XCTAssertEqual(arranged[c], source[c])
    }
}
