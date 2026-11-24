import SwiftUI

/// Lets `Binding.isPresent` work for any optional.
protocol OptionalValue {
    var isSome: Bool { get }
    static var noValue: Self { get }
}

extension Optional: OptionalValue {
    var isSome: Bool { self != nil }
    static var noValue: Self { nil }
}

extension Binding where Value: OptionalValue {
    /// True while the optional has a value; setting it false clears the value.
    var isPresent: Binding<Bool> {
        Binding<Bool>(get: { wrappedValue.isSome }, set: { if !$0 { wrappedValue = .noValue } })
    }
}
