import Foundation

/// A slot in a formation, in normalised "attacking" coordinates:
/// x 0 = own goal line → 1 = opponent goal line; y 0 = left touchline → 1 = right
/// (as seen when attacking).
public struct FormationSlot: Codable, Sendable, Equatable, Identifiable {
    public var index: Int
    public var role: String
    public var x: Double
    public var y: Double
    public var id: Int { index }

    public init(index: Int, role: String, x: Double, y: Double) {
        self.index = index; self.role = role; self.x = x; self.y = y
    }
}

public struct FormationTemplate: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var format: TeamFormat
    public var slots: [FormationSlot]   // slot 0 is the goalkeeper
    public var id: String { name + format.rawValue }

    public init(name: String, format: TeamFormat, slots: [FormationSlot]) {
        self.name = name; self.format = format; self.slots = slots
    }

    /// Line counts from back to front, e.g. [4, 3, 3], excluding the goalkeeper.
    public var lines: [Int] { name.split(separator: "-").compactMap { Int($0) } }

    /// Builds a template from line counts, spreading each line evenly across the width.
    public static func make(_ name: String, format: TeamFormat, roles: [[String]]) -> FormationTemplate {
        var slots = [FormationSlot(index: 0, role: "GK", x: 0.04, y: 0.5)]
        let n = roles.count
        for (li, line) in roles.enumerated() {
            let x = 0.2 + 0.5 * Double(li) / Double(max(n - 1, 1))
            for (pi, role) in line.enumerated() {
                let y = (Double(pi) + 0.5) / Double(line.count)
                slots.append(FormationSlot(index: slots.count, role: role, x: x, y: 0.1 + 0.8 * y))
            }
        }
        return FormationTemplate(name: name, format: format, slots: slots)
    }

    public static let presets: [FormationTemplate] = [
        make("4-3-3", format: .elevenASide, roles: [["LB", "CB", "CB", "RB"], ["CM", "CM", "CM"], ["LW", "ST", "RW"]]),
        make("4-4-2", format: .elevenASide, roles: [["LB", "CB", "CB", "RB"], ["LM", "CM", "CM", "RM"], ["ST", "ST"]]),
        make("4-2-3-1", format: .elevenASide, roles: [["LB", "CB", "CB", "RB"], ["DM", "DM"], ["LW", "AM", "RW"], ["ST"]]),
        make("3-5-2", format: .elevenASide, roles: [["CB", "CB", "CB"], ["LWB", "CM", "CM", "CM", "RWB"], ["ST", "ST"]]),
        make("3-4-3", format: .elevenASide, roles: [["CB", "CB", "CB"], ["LM", "CM", "CM", "RM"], ["LW", "ST", "RW"]]),
        make("5-3-2", format: .elevenASide, roles: [["LWB", "CB", "CB", "CB", "RWB"], ["CM", "CM", "CM"], ["ST", "ST"]]),
        make("2-3-1", format: .sevenASide, roles: [["CB", "CB"], ["LM", "CM", "RM"], ["ST"]]),
        make("3-2-1", format: .sevenASide, roles: [["LB", "CB", "RB"], ["CM", "CM"], ["ST"]]),
        make("2-1-2-1", format: .sevenASide, roles: [["CB", "CB"], ["DM"], ["LM", "RM"], ["ST"]]),
        make("2-2", format: .fiveASide, roles: [["LB", "RB"], ["LF", "RF"]]),
        make("1-2-1", format: .fiveASide, roles: [["CB"], ["LM", "RM"], ["ST"]]),
        make("2-1-1", format: .fiveASide, roles: [["LB", "RB"], ["CM"], ["ST"]]),
        make("1-1-2", format: .fiveASide, roles: [["CB"], ["CM"], ["LF", "RF"]]),
        make("3-1", format: .fiveASide, roles: [["LB", "CB", "RB"], ["ST"]]),
    ]

    public static func presets(for format: TeamFormat) -> [FormationTemplate] {
        presets.filter { $0.format == format }
    }
}

/// Converts pitch metres to normalised attacking coordinates for one team.
public struct AttackFrame: Sendable, Equatable {
    public let dimensions: PitchDimensions
    /// True when the team attacks towards x = length (left to right as seen from the camera).
    public let attacksRight: Bool

    public init(dimensions: PitchDimensions, attacksRight: Bool) {
        self.dimensions = dimensions; self.attacksRight = attacksRight
    }

    public func normalise(_ p: Point2D) -> Point2D {
        let x = p.x / dimensions.length, y = p.y / dimensions.width
        // Attacking right: the left touchline (when facing the opponent goal) is the far side, y = 0.
        return attacksRight ? Point2D(x: x, y: y) : Point2D(x: 1 - x, y: 1 - y)
    }
}
