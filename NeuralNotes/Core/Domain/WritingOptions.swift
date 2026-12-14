import Foundation

public enum PenKind: String, Codable, CaseIterable, Sendable {
    case pen, pencil, monoline, fountainPen, watercolor, crayon, reed
    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .pen
    }
    public var title: String {
        switch self { case .pen: return "Penna"; case .pencil: return "Matita"; case .monoline: return "Monolinea"
        case .fountainPen: return "Stilografica"; case .watercolor: return "Acquerello"; case .crayon: return "Pastello"; case .reed: return "Calligrafica" }
    }
}
public enum EraserKind: String, Codable, CaseIterable, Sendable { case partial, stroke }
public struct PenPreset: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var kind: PenKind
    public var color: InkColor
    public var width: Double
    public init(kind: PenKind, color: InkColor, width: Double) { self.kind = kind; self.color = color; self.width = width }
    public var isValid: Bool { color.isValid && width.isFinite && (0.5...40).contains(width) }
}
public struct WritingOptions: Codable, Equatable, Sendable {
    public var pen = PenKind.pen
    public var eraser = EraserKind.partial
    public var eraserWidth: Double = 18
    public var markerOnly = false
    public var returnToPen = false
    public var presets: [PenPreset] = []
    /// Existing highlights keep the opacity stored with each stroke or mark.
    public static let defaultMarkerOpacity = 0.60
    public var markerOpacity: Double?
    public var effectiveMarkerOpacity: Double { markerOpacity ?? Self.defaultMarkerOpacity }
    public var markerWidth: Double?
    public var markerRecentWidths: [Double]?
    public var markerSnapWords: Bool?
    public var markerMode: MarkerInputMode?
    public var rectangleSnapLines: Bool?
    public var effectiveMarkerMode: MarkerInputMode { markerMode ?? (markerSnapWords == false ? .freehand : .words) }
    public var textStaysActive: Bool?
    public var eraserTarget: EraserTarget?
    public var eraseObjects: Bool?
    public var effectiveEraserTarget: EraserTarget { eraserTarget ?? (markerOnly ? .marker : .all) }
    public var erasesObjects: Bool { effectiveEraserTarget.includesObjects && eraseObjects != false }
    public init() { }
    public var isValid: Bool {
        eraserWidth.isFinite && (4...100).contains(eraserWidth) && presets.count <= 5 && presets.allSatisfy(\.isValid) &&
        (0.1...1).contains(effectiveMarkerOpacity) &&
        markerWidth.map { $0.isFinite && (1...80).contains($0) } != false &&
        (markerRecentWidths?.count ?? 0) <= 3 && (markerRecentWidths ?? []).allSatisfy { $0.isFinite && (1...80).contains($0) }
    }
}
