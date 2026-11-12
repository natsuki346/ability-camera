/// iPhone temporarily uses the camera role only. Re-enable the viewer role here.
enum AppFeatureFlags {
    static let viewerEnabled = false
}

enum RoleAvailability {
    static func isAvailable(role: String, isPhone: Bool, viewerEnabled: Bool = AppFeatureFlags.viewerEnabled) -> Bool {
        role != "viewer" || !isPhone || viewerEnabled
    }

    static func effectiveRole(rawValue: String, isPhone: Bool, viewerEnabled: Bool = AppFeatureFlags.viewerEnabled) -> String? {
        if isPhone && !viewerEnabled && (rawValue.isEmpty || rawValue == "viewer") { return "camera" }
        guard rawValue == "camera" || rawValue == "viewer" else { return nil }
        return rawValue
    }
}
