@main
enum RoleAvailabilityTests {
    static func main() {
        precondition(!RoleAvailability.isAvailable(role: "viewer", isPhone: true))
        precondition(RoleAvailability.isAvailable(role: "camera", isPhone: true))
        precondition(RoleAvailability.isAvailable(role: "viewer", isPhone: false), "iPad and Mac keep viewer access")
        precondition(RoleAvailability.effectiveRole(rawValue: "viewer", isPhone: true) == "camera",
                     "a previously selected iPhone viewer role must open the camera")
        precondition(RoleAvailability.effectiveRole(rawValue: "", isPhone: true) == "camera",
                     "iPhone should enter the camera path without a role switching prompt")
        precondition(RoleAvailability.effectiveRole(rawValue: "viewer", isPhone: false) == "viewer")
        precondition(RoleAvailability.effectiveRole(rawValue: "viewer", isPhone: true, viewerEnabled: true) == "viewer",
                     "the single flag must restore the viewer role")
        precondition(RoleAvailability.effectiveRole(rawValue: "", isPhone: true, viewerEnabled: true) == nil,
                     "restoring viewer mode must restore the role chooser")
        precondition(RoleAvailability.effectiveRole(rawValue: "unknown", isPhone: true) == nil)
        print("Role availability, legacy iPhone preference migration, and feature-flag restoration passed")
    }
}
