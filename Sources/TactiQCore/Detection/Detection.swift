import Foundation

/// The object categories TactiQ reasons about. A model's own label names are
/// mapped onto these through `DetectorLabelMap`.
///
/// Note on teams: the detector only says "player" / "goalkeeper". Home/away
/// assignment is a separate step (team classification, Milestone 3) and is
/// never inferred by the detector itself.
public enum DetectionClass: String, Codable, CaseIterable, Sendable {
    case player
    case goalkeeper
    case referee
    case ball

    /// Generic COCO-style "person" output from a non-football model maps here.
    /// It is kept distinct so the UI can flag that a generic model is in use.
    case person

    public var isHuman: Bool { self != .ball }
}

/// One detection in source-frame pixel coordinates.
public struct Detection: Hashable, Codable, Sendable {
    public var box: BoundingBox
    public var label: DetectionClass
    /// Final score in [0, 1] (objectness x class probability for YOLOX).
    public var confidence: Double
    /// Index of the class in the model's own label list.
    public var modelClassIndex: Int

    public init(box: BoundingBox, label: DetectionClass, confidence: Double, modelClassIndex: Int) {
        self.box = box
        self.label = label
        self.confidence = confidence
        self.modelClassIndex = modelClassIndex
    }
}

/// The detections produced for one video frame, with provenance needed to
/// audit them later (which model, at which frame time, how long it took).
public struct FrameDetections: Codable, Sendable {
    public var frameTimestamp: Double      // seconds since recording start
    public var sourceSize: Size2D
    public var detections: [Detection]
    public var inferenceMilliseconds: Double
    public var modelIdentifier: String

    public init(frameTimestamp: Double, sourceSize: Size2D, detections: [Detection],
                inferenceMilliseconds: Double, modelIdentifier: String) {
        self.frameTimestamp = frameTimestamp
        self.sourceSize = sourceSize
        self.detections = detections
        self.inferenceMilliseconds = inferenceMilliseconds
        self.modelIdentifier = modelIdentifier
    }

    public var players: [Detection] { detections.filter { $0.label.isHuman } }
    public var balls: [Detection] { detections.filter { $0.label == .ball } }
}

/// Maps a model's class-name list onto `DetectionClass`.
///
/// Models converted with `ml/convert_yolox_to_coreml.py` store their class
/// names in the Core ML user-defined metadata key `tactiq.classes` as a JSON
/// array. Unknown names are ignored (their detections are dropped), so a
/// generic 80-class COCO model yields only `person` and `sports ball`.
public struct DetectorLabelMap: Sendable, Equatable {
    public let modelLabels: [String]
    private let mapping: [Int: DetectionClass]

    public init(modelLabels: [String]) {
        self.modelLabels = modelLabels
        var m: [Int: DetectionClass] = [:]
        for (i, raw) in modelLabels.enumerated() {
            if let c = DetectorLabelMap.canonical(raw) { m[i] = c }
        }
        self.mapping = m
    }

    public func label(forIndex index: Int) -> DetectionClass? { mapping[index] }

    public var supportedClasses: Set<DetectionClass> { Set(mapping.values) }

    /// True when the model has football-specific classes rather than only a
    /// generic `person` class. The UI uses this to warn about generic models.
    public var isFootballSpecific: Bool {
        let s = supportedClasses
        return s.contains(.player) || s.contains(.goalkeeper)
    }

    public static func canonical(_ raw: String) -> DetectionClass? {
        let key = raw.lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespaces)
        switch key {
        case "player", "outfield player", "home player", "away player": return .player
        case "goalkeeper", "keeper", "gk": return .goalkeeper
        case "referee", "assistant referee", "linesman", "ref": return .referee
        case "ball", "football", "sports ball", "soccer ball": return .ball
        case "person": return .person
        default: return nil
        }
    }

    /// Parse the `tactiq.classes` metadata value (a JSON array of strings).
    public static func parseMetadataClasses(_ json: String) -> [String]? {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        return arr
    }
}
