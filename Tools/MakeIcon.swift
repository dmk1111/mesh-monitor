import SwiftUI
import AppKit

// Renders the 1024×1024 app icon master. Usage: make-icon <output.png>
struct IconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(red: 0.36, green: 0.62, blue: 1.0), Color(red: 0.0, green: 0.38, blue: 0.92)],
                    startPoint: .top, endPoint: .bottom))
                .overlay(
                    RoundedRectangle(cornerRadius: 185, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 4))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.28), radius: 20, y: 12)
            Image(systemName: "wifi.router.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 520, height: 520)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.15), radius: 6, y: 4)
        }
        .frame(width: 1024, height: 1024)
    }
}

@main
struct MakeIcon {
    @MainActor
    static func main() {
        let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
        let renderer = ImageRenderer(content: IconView())
        renderer.scale = 1
        guard let cg = renderer.cgImage else { exit(1) }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
        try? png.write(to: URL(fileURLWithPath: out))
    }
}
