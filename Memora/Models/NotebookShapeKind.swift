import Foundation

enum NotebookShapeKind: String, CaseIterable, Identifiable, Sendable {
    case line
    case rectangle
    case ellipse
    case arrow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .line: return "Line"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .arrow: return "Arrow"
        }
    }
}
