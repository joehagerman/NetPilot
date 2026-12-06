#if !arch(arm64)
#error("NetPilot requires Apple Silicon (arm64 / M-series Macs).")
#endif

import Foundation

public struct NetPilotCore {
    public static func version() -> String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "4.0.0"
    }
}
