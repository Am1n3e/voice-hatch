import Foundation

/// Local macOS notification names and payload keys shared by the app and CLI.
/// Requests contain only the config directory and an opaque correlation ID.
public enum ConfigurationReload {
    public static let request = Notification.Name("local.voicehatch.configuration.reload")
    public static let reply = Notification.Name("local.voicehatch.configuration.reload.reply")
    public static let bundleIdentifier = "local.voicehatch"
    public static let directoryKey = "directory"
    public static let successKey = "success"
    public static let errorKey = "error"
}
