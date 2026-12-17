// Mirrors apps/aionui/packages/desktop/src/renderer/utils/model/fullAccessModes.ts and the copy in
// renderer/components/agent/useFullAccessGuard.tsx + renderer/services/i18n/locales/en-US/agentMode.json.
import Foundation

public enum FullAccessModes {
    /// The web's set, plus `agent-full-access`: the value the phone's own fixtures show for YOLO.
    private static let modes: Set<String> = [
        "yolo", "yoloNoSandbox", "bypass", "bypassPermissions", "full-access", "agent-full-access",
    ]

    public static func isFullAccess(_ mode: String?) -> Bool {
        mode.map { modes.contains($0) } ?? false
    }

    public static let alertTitle = "Switch to full access?"
    public static let alertMessage =
        "Full access runs every command and edits every file without asking you first. The agent can change or delete anything your account can reach."
    public static let confirmLabel = "Switch to full access"
    public static let cancelLabel = "Cancel"
}
