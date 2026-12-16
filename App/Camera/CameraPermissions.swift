import AVFoundation

enum PermissionState: Equatable {
    case notDetermined, authorized, denied, restricted

    init(_ s: AVAuthorizationStatus) {
        switch s {
        case .authorized: self = .authorized
        case .denied: self = .denied
        case .restricted: self = .restricted
        case .notDetermined: self = .notDetermined
        @unknown default: self = .denied
        }
    }
}

enum CameraPermissions {
    static var video: PermissionState { PermissionState(AVCaptureDevice.authorizationStatus(for: .video)) }
    static var audio: PermissionState { PermissionState(AVCaptureDevice.authorizationStatus(for: .audio)) }

    /// Requests camera (required) and microphone (optional: recording continues
    /// silently without it).
    static func request() async -> (video: PermissionState, audio: PermissionState) {
        if video == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .video) }
        if audio == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        return (video, audio)
    }
}
