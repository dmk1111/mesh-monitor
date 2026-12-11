import SwiftUI
import AppKit

// Usage: checks <output-dir>
// Runs grouping checks on made-up scan data and renders the panel in light and dark mode.
@main
struct RenderPreview {
    static func radio(_ bssid: String, _ ssid: String?, _ rssi: Int, _ channel: Int, _ model: String? = nil) -> Radio {
        Radio(bssid: bssid, key: macKey(bssid)!, ssid: ssid, rssi: rssi, channel: channel,
              band: channel > 14 ? "5 GHz" : "2.4 GHz", model: model)
    }

    @MainActor
    static func scenario(ssid: String, connected: String, scan: [Radio], gateway: String?, into m: Monitor? = nil) -> Monitor {
        let monitor = m ?? Monitor(live: false)
        monitor.authorized = true
        monitor.ssid = ssid
        monitor.currentBSSID = connected
        if let c = scan.first(where: { $0.bssid == connected }) {
            monitor.currentRSSI = c.rssi
            monitor.currentBand = c.band
            monitor.currentChannel = c.channel
        }
        monitor.txRate = 866
        monitor.ingest(scan, gatewayKey: gateway.flatMap(macKey), scannedSSID: ssid)
        return monitor
    }

    @MainActor
    static func describe(_ m: Monitor) -> [String] {
        m.visibleUnits.map { u in
            "\(m.name(of: u)) [\(m.subtitle(of: u) ?? "-")]\(m.connectedUnit?.id == u.id ? " *" : "") bands=\(m.radios(for: u).map(\.band).sorted())"
        }
    }

    static func expect(_ ok: Bool, _ label: String) {
        print("\(ok ? "PASS" : "FAIL")  \(label)")
        if !ok { failures += 1 }
    }

    nonisolated(unsafe) static var failures = 0

    @MainActor
    static func main() {
        let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

        // Home mesh: router + one satellite, 5 GHz and 2.4 GHz under different network names.
        let home = [
            radio("A4:2B:B0:10:20:3E", "Home", -55, 40, "Archer AX55"),
            radio("A4:2B:B0:10:20:3F", "Home 2.4", -52, 12, "Archer AX55"),
            radio("C0:06:C3:55:66:72", "Home", -52, 40, "Archer AX55"),
            radio("C0:06:C3:55:66:73", "Home 2.4", -46, 12),
            radio("10:20:30:40:50:60", "Neighbour", -80, 1),
        ]
        let m = scenario(ssid: "Home", connected: "C0:06:C3:55:66:72", scan: home, gateway: "A4:2B:B0:10:20:40")
        print(describe(m).joined(separator: "\n"))
        expect(m.units.count == 2, "home mesh shows 2 units")
        expect(m.sortedUnits.first?.isGateway == true, "router identified as main")
        expect(m.sortedUnits.allSatisfy { m.radios(for: $0).count == 2 }, "each unit has both bands")

        let sat = m.sortedUnits[1]
        m.rename(sat, to: "Living room")
        _ = scenario(ssid: "Home 2.4", connected: "C0:06:C3:55:66:73", scan: home, gateway: "A4:2B:B0:10:20:40", into: m)
        print(describe(m).joined(separator: "\n"))
        expect(m.units.count == 2, "same 2 units on the 2.4 GHz network name")
        expect(m.connectedUnit.map { m.name(of: $0) } == "Living room", "custom name kept across network names")

        // Mesh pack with near-sequential MACs on the same channel must stay two units.
        let pack = [
            radio("70:4F:57:00:00:10", "Pack", -50, 36),
            radio("70:4F:57:00:00:14", "Pack", -60, 36),
        ]
        let p = scenario(ssid: "Pack", connected: "70:4F:57:00:00:10", scan: pack, gateway: nil)
        expect(p.units.count == 2, "near-sequential units on the same channel are not merged")

        // Office network with many access points: panel is capped.
        let office = (0..<12).map { i in radio(String(format: "3C:61:04:%02X:00:01", i * 4), "Office", -50 - i * 3, 36) }
        let o = scenario(ssid: "Office", connected: "3C:61:04:2C:00:01", scan: office, gateway: nil)
        expect(o.units.count == 12, "office network finds 12 access points")
        expect(o.visibleUnits.count == maxVisibleUnits, "panel shows at most \(maxVisibleUnits)")
        expect(o.visibleUnits.contains { $0.id == o.connectedUnit?.id }, "connected access point is always shown")

        _ = scenario(ssid: "Home", connected: "C0:06:C3:55:66:72", scan: home, gateway: "A4:2B:B0:10:20:40", into: m)
        m.lastScan = Date().addingTimeInterval(-6)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            let url = URL(fileURLWithPath: outDir).appendingPathComponent("panel-\(name).png")
            if snapshot(framedPanel(m).padding(24), appearance: appearance, to: url) { print(url.path) }
        }
        for (name, size) in [("share", CGSize(width: 1200, height: 630)), ("github-social", CGSize(width: 1280, height: 640))] {
            let url = URL(fileURLWithPath: outDir).appendingPathComponent("\(name).png")
            if snapshot(ShareCard(panel: framedPanel(m), size: size), appearance: .darkAqua, to: url) { print(url.path) }
        }
        exit(failures == 0 ? 0 : 1)
    }

    // Draws through a real AppKit window so native buttons and toggles render.
    @MainActor
    static func framedPanel(_ m: Monitor) -> some View {
        PanelView(monitor: m)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
    }

    static func snapshot<V: View>(_ content: V, appearance: NSAppearance.Name, to url: URL) -> Bool {
        let host = NSHostingView(rootView: content)
        host.appearance = NSAppearance(named: appearance)
        host.setFrameSize(host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}

// Social share card: 1200×630 for Open Graph, 1280×640 for the GitHub repository preview.
struct ShareCard<Panel: View>: View {
    let panel: Panel
    let size: CGSize

    var body: some View {
        HStack(alignment: .center, spacing: 48) {
            VStack(alignment: .leading, spacing: 20) {
                if let icon = NSImage(contentsOfFile: "Resources/AppIcon.icns") {
                    Image(nsImage: icon).resizable().frame(width: 132, height: 132).padding(.leading, -14)
                }
                Text("Mesh Monitor")
                    .font(.system(size: 70, weight: .bold))
                    .foregroundStyle(.white)
                Text("See which mesh Wi-Fi unit your Mac is connected to and how strong each one is.")
                    .font(.system(size: 30, weight: .regular))
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Free and open source for macOS")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color(red: 0.45, green: 0.7, blue: 1.0))
            }
            .frame(width: 560, alignment: .leading)
            panel
                .frame(width: 340)
                .scaleEffect(1.18)
                .frame(width: 400)
                .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
        }
        .frame(width: size.width, height: size.height)
        .background(
            LinearGradient(colors: [Color(red: 0.07, green: 0.1, blue: 0.2), Color(red: 0.02, green: 0.2, blue: 0.45)],
                           startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}
