import Photos

/// What the phone allows us to do with the Photos library, reduced to what the UI needs.
enum PhotosAccess: Equatable, Sendable {
    case granted
    /// The user limited access to selected photos. Adding videos still works.
    case limited
    /// The user said no (or never allowed it). Only Settings can change that.
    case denied
    /// A parental or device policy blocks Photos. The user cannot change it in Settings.
    case restricted

    init(_ status: PHAuthorizationStatus) {
        switch status {
        case .authorized: self = .granted
        case .limited: self = .limited
        case .restricted: self = .restricted
        case .denied, .notDetermined: self = .denied
        @unknown default: self = .denied
        }
    }

    var canSave: Bool { self == .granted || self == .limited }

    /// Only a denial can be fixed by the user in Settings.
    var canOpenSettings: Bool { self == .denied }

    var message: String? {
        switch self {
        case .granted, .limited: nil
        case .denied: "VisoSwap cannot add videos to Photos. Allow adding to Photos in Settings, or use Share to save it elsewhere."
        case .restricted: "Photos is restricted on this device, so the video cannot be saved there. Use Share to save it elsewhere."
        }
    }
}
