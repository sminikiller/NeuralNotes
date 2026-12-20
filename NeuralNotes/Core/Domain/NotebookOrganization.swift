import Foundation

public struct NotebookOrganization: Codable, Equatable, Sendable {
    public static let maxTags = 20
    public static let maxTagLength = 32

    public struct TagConflict: Error, Sendable {
        public let current: [String]
    }

    public var tags: [String] = []
    public var pinned = false
    public var inbox = false
    public init() {}
    public var isValid: Bool {
        tags.count <= Self.maxTags && Set(tags).count == tags.count && tags.allSatisfy {
            !$0.isEmpty && $0.count <= Self.maxTagLength && !$0.contains(where: { $0.isNewline || $0 == "," })
        }
    }
    public static func tags(from text: String) -> [String] {
        var seen = Set<String>()
        // An over-limit draft must fail validation instead of silently losing tags.
        return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
