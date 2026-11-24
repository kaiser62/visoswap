import Foundation

/// A photo the user picked, waiting to be cropped in the face import sheet.
struct PickedPhoto: Identifiable {
    let id = UUID()
    let data: Data
}
