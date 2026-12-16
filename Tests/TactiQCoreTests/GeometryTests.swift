import XCTest
@testable import TactiQCore

final class GeometryTests: XCTestCase {
    func testIoUIdenticalAndDisjoint() {
        let a = BoundingBox(x: 0, y: 0, width: 10, height: 10)
        XCTAssertEqual(a.iou(with: a), 1, accuracy: 1e-9)
        XCTAssertEqual(a.iou(with: BoundingBox(x: 20, y: 20, width: 5, height: 5)), 0)
    }

    func testIoUPartialOverlap() {
        let a = BoundingBox(x: 0, y: 0, width: 10, height: 10)
        let b = BoundingBox(x: 5, y: 0, width: 10, height: 10)
        // intersection 50, union 150
        XCTAssertEqual(a.iou(with: b), 50.0 / 150.0, accuracy: 1e-9)
    }

    func testFootPointIsBottomCentre() {
        let b = BoundingBox(x: 10, y: 20, width: 4, height: 30)
        XCTAssertEqual(b.footPoint, Point2D(x: 12, y: 50))
    }

    func testClampRemovesOutsideBoxes() {
        let size = Size2D(width: 100, height: 50)
        XCTAssertNil(BoundingBox(x: 200, y: 0, width: 10, height: 10).clamped(to: size))
        XCTAssertEqual(BoundingBox(x: -5, y: 40, width: 10, height: 20).clamped(to: size),
                       BoundingBox(minX: 0, minY: 40, maxX: 5, maxY: 50))
    }

    func testLetterboxTopLeftRoundTrip() {
        let lb = LetterboxTransform(sourceSize: Size2D(width: 1920, height: 1080),
                                    inputSize: Size2D(width: 640, height: 640), alignment: .topLeft)
        XCTAssertEqual(lb.scale, 1.0 / 3.0, accuracy: 1e-12)
        let p = Point2D(x: 960, y: 540)
        let back = lb.toSource(lb.toInput(p))
        XCTAssertEqual(back.x, p.x, accuracy: 1e-9)
        XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
    }

    func testLetterboxCenterPadding() {
        let lb = LetterboxTransform(sourceSize: Size2D(width: 1920, height: 1080),
                                    inputSize: Size2D(width: 640, height: 640), alignment: .center)
        // 1080 * (1/3) = 360 tall, so 140 px padding above and below
        XCTAssertEqual(lb.padY, 140, accuracy: 1e-9)
        XCTAssertEqual(lb.padX, 0, accuracy: 1e-9)
        let src = lb.toSource(Point2D(x: 320, y: 140))
        XCTAssertEqual(src.x, 960, accuracy: 1e-9)
        XCTAssertEqual(src.y, 0, accuracy: 1e-9)
    }
}
