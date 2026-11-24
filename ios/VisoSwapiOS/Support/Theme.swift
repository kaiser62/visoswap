import SwiftUI

/// Palette of mockup A (the /mobile web page). Light and dark values live in Assets.xcassets.
extension ShapeStyle where Self == Color {
    static var vsBackground: Color { Color("VSBackground") }
    static var vsCard: Color { Color("VSCard") }
    static var vsRaised: Color { Color("VSRaised") }
    static var vsLine: Color { Color("VSLine") }
    static var vsText: Color { Color("VSText") }
    static var vsMuted: Color { Color("VSMuted") }
    static var vsActive: Color { Color("VSActive") }
    static var vsGood: Color { Color("VSGood") }
    static var vsBad: Color { Color("VSBad") }
    static var vsWarn: Color { Color("VSWarn") }
}
