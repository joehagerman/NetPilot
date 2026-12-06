import Foundation

public enum RelativeAgeFormatter {
    /// Formats elapsed time since `date` relative to `now` progressing cleanly:
    /// seconds (`0s ago`–`59s ago`) → minutes (`1m ago`–`59m ago`) → hours (`1h ago`–`23h ago`) → simple days (`1d ago`, `2d ago`, ...).
    public static func string(since date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 60 {
            return "\(elapsed)s ago"
        }
        let minutes = elapsed / 60
        if minutes < 60 {
            return "\(minutes)m ago"
        }
        let hours = elapsed / 3600
        if hours < 24 {
            return "\(hours)h ago"
        }
        let days = elapsed / 86_400
        return "\(days)d ago"
    }

    public static let defaultStaleThresholdSeconds: TimeInterval = 180

    /// Returns `true` when `now` is at least `thresholdSeconds` (default 3 minutes / 180s) past `date`.
    public static func isStale(
        since date: Date,
        now: Date = Date(),
        thresholdSeconds: TimeInterval = defaultStaleThresholdSeconds
    ) -> Bool {
        now.timeIntervalSince(date) >= thresholdSeconds
    }
}
