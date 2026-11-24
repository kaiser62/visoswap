import SwiftUI

extension Binding where Value == String? {
    /// A sheet item for an optional string.
    var asIdentifiable: Binding<IdentifiedString?> {
        Binding<IdentifiedString?>(get: { wrappedValue.map(IdentifiedString.init) }, set: { wrappedValue = $0?.value })
    }
}

struct IdentifiedString: Identifiable, Equatable {
    let value: String
    var id: String { value }
}
