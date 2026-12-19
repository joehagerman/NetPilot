import SwiftUI
import CoreImage.CIFilterBuiltins
import AppKit

/// Local-only Wi-Fi QR Code share sheet (`CIQRCodeGenerator`).
/// Never stores, persists, or logs Wi-Fi passwords.
struct WiFiQRShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var ssid: String
    @State private var password: String = ""
    @State private var security: String = "WPA"
    @State private var isHidden: Bool = false

    init(initialSSID: String) {
        _ssid = State(initialValue: initialSSID)
    }

    private var qrPayload: String {
        let esc = { (s: String) in
            s.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: ";", with: "\\;")
             .replacingOccurrences(of: ",", with: "\\,")
             .replacingOccurrences(of: ":", with: "\\:")
        }
        let sec = (security == "nopass") ? "nopass" : "WPA"
        let pwdPart = (sec == "nopass") ? "" : "P:\(esc(password));"
        return "WIFI:T:\(sec);S:\(esc(ssid));\(pwdPart)H:\(isHidden ? "true" : "false");;"
    }

    private var qrImage: NSImage? {
        guard !ssid.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(qrPayload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: 220, height: 220))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Share Wi-Fi QR Code", systemImage: "qrcode")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    password = ""
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Text("Generated 100% locally in memory. Passwords are never saved to disk or logged.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                TextField("Network Name (SSID)", text: $ssid)
                Picker("Security", selection: $security) {
                    Text("WPA2 / WPA3").tag("WPA")
                    Text("Open (No Password)").tag("nopass")
                }
                if security != "nopass" {
                    SecureField("Password (not stored)", text: $password)
                }
                Toggle("Hidden network", isOn: $isHidden)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                if let img = qrImage {
                    Image(nsImage: img)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 190, height: 190)
                        .padding(10)
                        .background(Color.white)
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.gray.opacity(0.25), lineWidth: 1))
                } else {
                    Text("Enter an SSID to generate QR code")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(height: 190)
                }
                Spacer()
            }
        }
        .padding(18)
        .frame(width: 390)
        .onDisappear { password = "" }
    }
}
