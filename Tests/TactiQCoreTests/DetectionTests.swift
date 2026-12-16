import XCTest
@testable import TactiQCore

final class DetectionTests: XCTestCase {
    let labels = DetectorLabelMap(modelLabels: ["player", "goalkeeper", "referee", "ball"])
    let input = Size2D(width: 640, height: 640)

    /// Builds one decoded YOLOX row: cx, cy, w, h, obj, class scores.
    func row(_ cx: Float, _ cy: Float, _ w: Float, _ h: Float, obj: Float, cls: [Float]) -> [Float] {
        [cx, cy, w, h, obj] + cls
    }

    func testLabelMapCanonicalisesNames() {
        let m = DetectorLabelMap(modelLabels: ["person", "bicycle", "sports ball", "Goal_Keeper"])
        XCTAssertEqual(m.label(forIndex: 0), .person)
        XCTAssertNil(m.label(forIndex: 1))
        XCTAssertEqual(m.label(forIndex: 2), .ball)
        XCTAssertNil(m.label(forIndex: 3), "unrecognised spelling must not be guessed")
        XCTAssertFalse(m.isFootballSpecific)
        XCTAssertTrue(labels.isFootballSpecific)
    }

    func testMetadataClassParsing() {
        XCTAssertEqual(DetectorLabelMap.parseMetadataClasses("[\"player\",\"ball\"]"), ["player", "ball"])
        XCTAssertNil(DetectorLabelMap.parseMetadataClasses("not json"))
    }

    func testDecodeMapsToSourceAndThresholds() throws {
        let dec = YOLOXDecoder(inputSize: input, numClasses: 4)
        let lb = LetterboxTransform(sourceSize: Size2D(width: 1920, height: 1080), inputSize: input,
                                    alignment: .topLeft)
        var out: [Float] = []
        out += row(100, 100, 20, 60, obj: 0.9, cls: [0.95, 0.02, 0.01, 0.0])   // player, kept
        out += row(300, 200, 6, 6, obj: 0.5, cls: [0.0, 0.0, 0.0, 0.8])       // ball 0.40 < 0.45, dropped
        out += row(400, 200, 6, 6, obj: 0.9, cls: [0.0, 0.0, 0.0, 0.9])       // ball 0.81, kept
        out += row(500, 100, 20, 60, obj: 0.1, cls: [0.9, 0, 0, 0])           // low objectness
        let dets = try dec.decode(output: out, labelMap: labels, letterbox: lb)
        XCTAssertEqual(dets.count, 2)
        let player = try XCTUnwrap(dets.first { $0.label == .player })
        XCTAssertEqual(player.confidence, 0.9 * 0.95, accuracy: 1e-6)
        XCTAssertEqual(player.box.center.x, 300, accuracy: 1e-6)  // 100 * 3
        XCTAssertEqual(player.box.height, 180, accuracy: 1e-6)
        XCTAssertEqual(dets.filter { $0.label == .ball }.count, 1)
    }

    func testDecodeValuesFirstLayoutMatchesAnchorsFirst() throws {
        let lb = LetterboxTransform(sourceSize: input, inputSize: input, alignment: .topLeft)
        let rows = [row(100, 100, 20, 60, obj: 0.9, cls: [0.95, 0, 0, 0]),
                    row(400, 300, 20, 60, obj: 0.8, cls: [0, 0.9, 0, 0])]
        let anchorsFirst = rows.flatMap { $0 }
        var valuesFirst = [Float](repeating: 0, count: anchorsFirst.count)
        for a in 0..<2 { for k in 0..<9 { valuesFirst[k * 2 + a] = rows[a][k] } }
        let d1 = try YOLOXDecoder(inputSize: input, numClasses: 4).decode(output: anchorsFirst, labelMap: labels, letterbox: lb)
        let d2 = try YOLOXDecoder(inputSize: input, numClasses: 4, layout: .valuesFirst)
            .decode(output: valuesFirst, labelMap: labels, letterbox: lb)
        XCTAssertEqual(d1, d2)
    }

    func testRawGridDecoding() throws {
        // 64x64 input: strides 8,16,32 -> 64 + 16 + 4 = 84 anchors.
        let small = Size2D(width: 64, height: 64)
        let dec = YOLOXDecoder(inputSize: small, numClasses: 4, boxesDecoded: false)
        XCTAssertEqual(dec.expectedAnchorCount, 84)
        var out = [Float](repeating: 0, count: 84 * 9)
        // Anchor index 27 = stride 8, grid (x=3, y=3). Raw offsets 0.5 -> centre (3.5*8)=28.
        let a = 27
        out[a * 9 + 0] = 0.5; out[a * 9 + 1] = 0.5
        out[a * 9 + 2] = log(2); out[a * 9 + 3] = log(4)   // w = 2*8 = 16, h = 4*8 = 32
        out[a * 9 + 4] = 0.9; out[a * 9 + 5] = 0.9
        let lb = LetterboxTransform(sourceSize: small, inputSize: small, alignment: .topLeft)
        let dets = try dec.decode(output: out, labelMap: labels, letterbox: lb)
        XCTAssertEqual(dets.count, 1)
        XCTAssertEqual(dets[0].box.center.x, 28, accuracy: 1e-4)
        XCTAssertEqual(dets[0].box.center.y, 28, accuracy: 1e-4)
        XCTAssertEqual(dets[0].box.width, 16, accuracy: 1e-4)
        XCTAssertEqual(dets[0].box.height, 32, accuracy: 1e-4)
    }

    func testDecodeRejectsWrongShape() {
        let dec = YOLOXDecoder(inputSize: input, numClasses: 4)
        let lb = LetterboxTransform(sourceSize: input, inputSize: input, alignment: .topLeft)
        XCTAssertThrowsError(try dec.decode(output: [1, 2, 3], labelMap: labels, letterbox: lb))
    }

    func testNMSSuppressesOverlapsWithinGroupOnly() {
        let box = BoundingBox(x: 0, y: 0, width: 10, height: 20)
        let shifted = BoundingBox(x: 1, y: 0, width: 10, height: 20)
        let dets = [
            Detection(box: box, label: .player, confidence: 0.9, modelClassIndex: 0),
            Detection(box: shifted, label: .goalkeeper, confidence: 0.6, modelClassIndex: 1), // same person
            Detection(box: shifted, label: .referee, confidence: 0.5, modelClassIndex: 2),    // other group
            Detection(box: BoundingBox(x: 50, y: 50, width: 10, height: 20), label: .player,
                      confidence: 0.7, modelClassIndex: 0),
        ]
        let kept = NonMaximumSuppression.apply(dets, iouThreshold: 0.5)
        XCTAssertEqual(kept.map(\.label), [.player, .player, .referee])
        XCTAssertEqual(NonMaximumSuppression.apply(dets, iouThreshold: 0.5, maxDetections: 1).count, 1)
    }
}
