import SwiftUI
import CoreWLAN
import CoreLocation
import ServiceManagement

// MARK: - MAC addresses

func macBytes(_ s: String) -> [UInt8]? {
    let parts = s.split(whereSeparator: { $0 == ":" || $0 == "-" })
    guard parts.count == 6 else { return nil }
    let bytes = parts.compactMap { UInt8($0, radix: 16) }
    return bytes.count == 6 ? bytes : nil
}

func normalizedMAC(_ s: String) -> String {
    guard let b = macBytes(s) else { return s.uppercased() }
    return b.map { String(format: "%02X", $0) }.joined(separator: ":")
}

// A device's radios get BSSIDs a few steps away from its base MAC, sometimes with the
// locally administered bit set, so compare MACs as numbers with that bit cleared.
func macKey(_ s: String) -> UInt64? {
    guard var b = macBytes(s) else { return nil }
    b[0] &= ~0x02
    return b.reduce(0) { ($0 << 8) | UInt64($1) }
}

let radioTolerance: UInt64 = 7

func sameDevice(_ a: UInt64, _ b: UInt64) -> Bool {
    (a > b ? a - b : b - a) <= radioTolerance
}

func runTool(_ path: String, _ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8)
}

func defaultGatewayMAC() -> String? {
    guard let route = runTool("/sbin/route", ["-n", "get", "default"]),
          let line = route.split(separator: "\n").first(where: { $0.contains("gateway:") }),
          let ip = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces),
          !ip.isEmpty,
          let arp = runTool("/usr/sbin/arp", ["-n", ip]),
          let range = arp.range(of: #"at ([0-9a-fA-F:]{11,17}) "#, options: .regularExpression)
    else { return nil }
    let mac = arp[range].dropFirst(3).trimmingCharacters(in: .whitespaces)
    return macBytes(mac) != nil ? normalizedMAC(mac) : nil
}

// MARK: - Beacon information

func wpsModelName(_ ie: Data?) -> String? {
    guard let ie else { return nil }
    let b = [UInt8](ie)
    var i = 0
    while i + 2 <= b.count {
        let type = b[i], start = i + 2, end = min(start + Int(b[i + 1]), b.count)
        if type == 221, end - start >= 4, b[start] == 0x00, b[start + 1] == 0x50, b[start + 2] == 0xF2, b[start + 3] == 0x04 {
            var j = start + 4
            while j + 4 <= end {
                let attr = Int(b[j]) << 8 | Int(b[j + 1])
                let len = Int(b[j + 2]) << 8 | Int(b[j + 3])
                let vs = j + 4, ve = min(vs + len, end)
                if attr == 0x1023, ve > vs,
                   let s = String(bytes: b[vs..<ve], encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !s.isEmpty {
                    return s
                }
                j = vs + len
            }
        }
        i = start + Int(b[i + 1])
    }
    return nil
}

func bandName(_ band: CWChannelBand?) -> String {
    guard let band else { return "?" }
    switch band {
    case .band2GHz: return "2.4 GHz"
    case .band5GHz: return "5 GHz"
    case .band6GHz: return "6 GHz"
    default: return "?"
    }
}

// MARK: - Model

struct Radio: Identifiable {
    var id: String { bssid }
    let bssid: String
    let key: UInt64
    let ssid: String?
    var rssi: Int
    let channel: Int
    let band: String
    let model: String?
}

extension Radio {
    init?(network n: CWNetwork) {
        guard let raw = n.bssid, let key = macKey(raw) else { return nil }
        self.init(
            bssid: normalizedMAC(raw), key: key, ssid: n.ssid, rssi: n.rssiValue,
            channel: n.wlanChannel?.channelNumber ?? 0, band: bandName(n.wlanChannel?.channelBand),
            model: wpsModelName(n.informationElementData))
    }
}

struct KnownUnit: Codable, Identifiable, Equatable {
    let id: String
    var keys: [UInt64]
    var customName: String?
    var model: String?
    var isGateway = false
    let firstSeen: Date
    var lastSeen: Date?
    var networks: [String]?

    func matches(_ key: UInt64) -> Bool {
        keys.contains { sameDevice($0, key) }
    }

    func belongs(to ssid: String) -> Bool {
        networks?.contains(ssid) ?? false
    }
}

// MARK: - Signal helpers

func dBm(_ rssi: Int) -> String {
    rssi < 0 ? "\u{2212}\(-rssi) dBm" : "\(rssi) dBm"
}

func estimatedMeters(rssi: Int, band: String) -> Double {
    let rssiAtOneMeter: Double = band == "2.4 GHz" ? -28 : -32
    let pathLossExponent = 3.0
    return max(0.5, pow(10, (rssiAtOneMeter - Double(rssi)) / (10 * pathLossExponent)))
}

func distanceText(_ meters: Double) -> String {
    if meters < 1 { return "< 1 m" }
    if meters < 10 { return String(format: "≈ %.0f m", meters) }
    return String(format: "≈ %.0f m", (meters / 5).rounded() * 5)
}

struct SignalQuality {
    let bars: Int
    let label: String
    let color: Color
}

func quality(_ rssi: Int) -> SignalQuality {
    switch rssi {
    case -55...0: return SignalQuality(bars: 4, label: "Excellent", color: .green)
    case -65 ..< -55: return SignalQuality(bars: 3, label: "Good", color: .green)
    case -75 ..< -65: return SignalQuality(bars: 2, label: "Fair", color: .orange)
    case -85 ..< -75: return SignalQuality(bars: 1, label: "Weak", color: .red)
    default: return SignalQuality(bars: 0, label: "Very weak", color: .red)
    }
}

// MARK: - Monitor

let maxVisibleUnits = 5
let forgetUnnamedAfter: TimeInterval = 14 * 24 * 3600
let storeKey = "knownUnits"

@MainActor
final class Monitor: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var ssid: String?
    @Published var currentBSSID: String?
    @Published var currentRSSI = 0
    @Published var currentBand = "?"
    @Published var currentChannel = 0
    @Published var txRate = 0.0
    @Published var radios: [Radio] = []
    @Published var allUnits: [KnownUnit] = []
    @Published var lastScan: Date?
    @Published var scanning = false
    @Published var authorized = false
    @Published var wifiOff = false

    private let client = CWWiFiClient.shared()
    private let locationManager = CLLocationManager()
    private var timers: [Timer] = []
    private var rescanRequested = false
    private var redactedRetries = 0
    private let live: Bool

    init(live: Bool = true) {
        self.live = live
        super.init()
        guard live else { return }
        allUnits = loadUnits()
        locationManager.delegate = self
        updateAuthorization()
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        refreshLink()
        scan()
        timers.append(Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshLink() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scan() }
        })
    }

    var units: [KnownUnit] {
        guard let ssid else { return [] }
        return allUnits.filter { $0.belongs(to: ssid) }
    }

    var sortedUnits: [KnownUnit] {
        units.sorted {
            if $0.isGateway != $1.isGateway { return $0.isGateway }
            return $0.firstSeen < $1.firstSeen
        }
    }

    var visibleUnits: [KnownUnit] {
        let all = sortedUnits
        guard all.count > maxVisibleUnits else { return all }
        let connectedID = connectedUnit?.id
        let strongest = all
            .filter { $0.id != connectedID }
            .map { ($0, radios(for: $0).first?.rssi ?? -200) }
            .filter { $0.1 > -200 }
            .sorted { $0.1 > $1.1 }
            .prefix(maxVisibleUnits - (connectedID == nil ? 0 : 1))
            .map(\.0.id)
        let keep = Set(strongest + [connectedID].compactMap { $0 })
        return all.filter { keep.contains($0.id) }
    }

    var hiddenUnitCount: Int { units.count - visibleUnits.count }

    var connectedUnit: KnownUnit? {
        guard let b = currentBSSID, let k = macKey(b) else { return nil }
        return allUnits.first { $0.matches(k) }
    }

    func name(of u: KnownUnit) -> String {
        if let n = u.customName { return n }
        if u.isGateway { return "Main router" }
        if units.count == 1 { return "Access point" }
        return "Mesh point \(meshNumber(of: u))"
    }

    func shortName(of u: KnownUnit) -> String {
        if let n = u.customName { return n.count > 12 ? String(n.prefix(11)) + "…" : n }
        if u.isGateway { return "Main" }
        if units.count == 1 { return "AP" }
        return "Mesh \(meshNumber(of: u))"
    }

    func subtitle(of u: KnownUnit) -> String? {
        var parts: [String] = []
        if u.customName != nil { parts.append(u.isGateway ? "Main router" : "Mesh point") }
        if let m = u.model { parts.append(m) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func meshNumber(of u: KnownUnit) -> Int {
        (sortedUnits.filter { !$0.isGateway }.firstIndex { $0.id == u.id } ?? 0) + 1
    }

    func radios(for u: KnownUnit) -> [Radio] {
        var list = radios.filter { u.matches($0.key) }
        if let b = currentBSSID, let k = macKey(b), u.matches(k) {
            if let i = list.firstIndex(where: { $0.bssid == b }) {
                list[i].rssi = currentRSSI
            } else {
                list.append(Radio(bssid: b, key: k, ssid: ssid, rssi: currentRSSI,
                                  channel: currentChannel, band: currentBand, model: nil))
            }
        }
        var byBand: [String: Radio] = [:]
        for r in list {
            guard let e = byBand[r.band] else { byBand[r.band] = r; continue }
            if rank(r) > rank(e) { byBand[r.band] = r }
        }
        return byBand.values.sorted { $0.rssi > $1.rssi }
    }

    private func rank(_ r: Radio) -> (Int, Int, Int) {
        (r.bssid == currentBSSID ? 1 : 0, r.ssid == ssid ? 1 : 0, r.rssi)
    }

    func refreshLink() {
        guard live, let iface = client.interface() else { return }
        wifiOff = !iface.powerOn()
        let newSSID = iface.ssid()
        let joinedNetwork = newSSID != ssid && newSSID != nil
        if newSSID != ssid {
            ssid = newSSID
            radios = []
        }
        let newBSSID = iface.bssid().map(normalizedMAC)
        let roamed = newBSSID != currentBSSID
        currentBSSID = newBSSID
        currentRSSI = iface.rssiValue()
        txRate = iface.transmitRate()
        let channel = iface.wlanChannel()
        currentBand = bandName(channel?.channelBand)
        currentChannel = channel?.channelNumber ?? 0
        if let b = newBSSID, let k = macKey(b), let ssid {
            let before = allUnits
            attach(key: k, ssid: ssid, blocked: [])
            if allUnits != before { saveUnits() }
        }
        if joinedNetwork {
            scan()
        } else if roamed, newBSSID != nil {
            scanIfStale(seconds: 5)
        }
    }

    func scanIfStale(seconds: TimeInterval) {
        if let last = lastScan, Date().timeIntervalSince(last) < seconds { return }
        scan()
    }

    func scan() {
        guard live, authorized, let iface = client.interface(), iface.powerOn() else { return }
        if scanning {
            rescanRequested = true
            return
        }
        scanning = true
        let currentSSID = ssid
        Task.detached(priority: .utility) {
            let networks = (try? iface.scanForNetworks(withSSID: nil)) ?? []
            var byBSSID: [String: Radio] = [:]
            for r in networks.compactMap(Radio.init(network:)) {
                if let e = byBSSID[r.bssid], e.rssi >= r.rssi { continue }
                byBSSID[r.bssid] = r
            }
            let gateway = defaultGatewayMAC()
            if UserDefaults.standard.bool(forKey: "diagnostics") {
                writeDiagnostics(networks: networks, ssid: currentSSID,
                                 connected: iface.bssid().map(normalizedMAC), gateway: gateway)
            }
            let scanned = Array(byBSSID.values)
            let redacted = !networks.isEmpty && scanned.isEmpty
            await MainActor.run {
                self.scanning = false
                if redacted {
                    if self.redactedRetries < 5 {
                        let delay = 3.0 * pow(2, Double(self.redactedRetries))
                        self.redactedRetries += 1
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.scan() }
                    }
                    return
                }
                self.redactedRetries = 0
                self.ingest(scanned, gatewayKey: gateway.flatMap(macKey), scannedSSID: currentSSID)
                self.lastScan = Date()
                if self.rescanRequested {
                    self.rescanRequested = false
                    self.scan()
                }
            }
        }
    }

    func ingest(_ scanned: [Radio], gatewayKey: UInt64?, scannedSSID: String?) {
        guard scannedSSID == ssid else { return }
        radios = scanned
        guard let ssid else { return }
        var members = scanned.filter { $0.ssid == ssid }
        if let b = currentBSSID, let k = macKey(b), !members.contains(where: { $0.bssid == b }) {
            members.append(Radio(bssid: b, key: k, ssid: ssid, rssi: currentRSSI,
                                 channel: currentChannel, band: currentBand, model: nil))
        }
        for r in members {
            // Two radios broadcasting the same network on the same channel are never one device.
            let blocked = Set(allUnits.filter { u in
                members.contains { o in o.bssid != r.bssid && o.channel == r.channel && u.keys.contains(o.key) }
            }.map(\.id))
            attach(key: r.key, ssid: ssid, blocked: blocked)
        }
        let now = Date()
        for i in allUnits.indices {
            let inRange = scanned.contains { allUnits[i].matches($0.key) }
            if inRange { allUnits[i].lastSeen = now }
            if allUnits[i].model == nil,
               let m = scanned.first(where: { $0.model != nil && allUnits[i].matches($0.key) })?.model {
                allUnits[i].model = m
            }
            if let g = gatewayKey, allUnits[i].belongs(to: ssid) {
                allUnits[i].isGateway = allUnits[i].matches(g)
            }
        }
        allUnits.removeAll { u in
            u.customName == nil && now.timeIntervalSince(u.lastSeen ?? u.firstSeen) > forgetUnnamedAfter
        }
        saveUnits()
    }

    private func attach(key k: UInt64, ssid: String, blocked: Set<String>) {
        let hits = allUnits.indices.filter { allUnits[$0].matches(k) && !blocked.contains(allUnits[$0].id) }
        guard let first = hits.first else {
            allUnits.append(KnownUnit(id: String(format: "%012llx", k), keys: [k], firstSeen: Date(),
                                      lastSeen: Date(), networks: [ssid]))
            return
        }
        if !allUnits[first].keys.contains(k) { allUnits[first].keys.append(k) }
        if !allUnits[first].belongs(to: ssid) { allUnits[first].networks = (allUnits[first].networks ?? []) + [ssid] }
        for extra in hits.dropFirst().reversed() {
            let other = allUnits[extra]
            allUnits[first].keys += other.keys
            allUnits[first].customName = allUnits[first].customName ?? other.customName
            allUnits[first].model = allUnits[first].model ?? other.model
            allUnits[first].networks = Array(Set((allUnits[first].networks ?? []) + (other.networks ?? [])))
            allUnits.remove(at: extra)
        }
    }

    func rename(_ u: KnownUnit, to name: String) {
        guard let i = allUnits.firstIndex(where: { $0.id == u.id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        allUnits[i].customName = trimmed.isEmpty ? nil : trimmed
        saveUnits()
    }

    func forget(_ u: KnownUnit) {
        allUnits.removeAll { $0.id == u.id }
        saveUnits()
    }

    private func loadUnits() -> [KnownUnit] {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: storeKey),
           let decoded = try? JSONDecoder().decode([KnownUnit].self, from: data) {
            return decoded
        }
        var migrated: [KnownUnit] = []
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix("units.") {
            guard let data = value as? Data,
                  let old = try? JSONDecoder().decode([KnownUnit].self, from: data) else { continue }
            let ssid = String(key.dropFirst("units.".count))
            migrated += old.map { var u = $0; u.networks = [ssid]; return u }
            defaults.removeObject(forKey: key)
        }
        return migrated
    }

    private func saveUnits() {
        guard live, let data = try? JSONEncoder().encode(allUnits) else { return }
        UserDefaults.standard.set(data, forKey: storeKey)
    }

    func updateAuthorization() {
        authorized = locationManager.authorizationStatus == .authorizedAlways
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.updateAuthorization()
            self.redactedRetries = 0
            self.refreshLink()
            self.scan()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

func writeDiagnostics(networks: Set<CWNetwork>, ssid: String?, connected: String?, gateway: String?) {
    let aps: [[String: Any]] = networks.map { n in
        [
            "bssid": n.bssid.map(normalizedMAC) ?? NSNull(),
            "ssid": n.ssid ?? NSNull(),
            "rssi": n.rssiValue,
            "channel": n.wlanChannel?.channelNumber ?? 0,
            "band": bandName(n.wlanChannel?.channelBand),
            "ie": n.informationElementData.map { $0.map { String(format: "%02x", $0) }.joined() } ?? NSNull(),
        ]
    }
    let payload: [String: Any] = [
        "time": ISO8601DateFormatter().string(from: Date()),
        "locationAuthorization": CLLocationManager().authorizationStatus.rawValue,
        "ssid": ssid ?? NSNull(),
        "connectedBSSID": connected ?? NSNull(),
        "gatewayMAC": gateway ?? NSNull(),
        "networks": aps,
    ]
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MeshMonitor", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: dir.appendingPathComponent("scan-dump.json"))
    }
}

// MARK: - Views

struct SignalBars: View {
    let bars: Int
    let color: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < bars ? color : Color.secondary.opacity(0.25))
                    .frame(width: 4, height: CGFloat(5 + i * 3))
            }
        }
    }
}

struct UnitRow: View {
    let name: String
    let subtitle: String?
    let isGateway: Bool
    let radios: [Radio]
    let connected: Bool
    let txRate: Double
    let onRename: (String) -> Void
    let onForget: () -> Void

    @State private var renaming = false
    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(connected ? Color.accentColor : Color.primary.opacity(0.1))
                Image(systemName: connected ? "wifi.router.fill" : "wifi.router")
                    .font(.system(size: 17, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(connected ? Color.white : Color.primary.opacity(radios.isEmpty ? 0.4 : 0.75))
            }
            .frame(width: 38, height: 38)
            .animation(.easeInOut(duration: 0.25), value: connected)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if renaming {
                        TextField("Name, e.g. Living room", text: $draft)
                            .textFieldStyle(.roundedBorder)
                            .focused($fieldFocused)
                            .onSubmit { finishRename() }
                            .onExitCommand { renaming = false }
                        Button(action: finishRename) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.borderless)
                        .help("Save name")
                    } else {
                        Text(name).fontWeight(.semibold).lineLimit(1)
                        Button(action: startRename) {
                            Image(systemName: "pencil")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(hovering ? Color.primary : Color.secondary.opacity(0.6))
                        }
                        .buttonStyle(.borderless)
                        .help("Rename")
                        .accessibilityLabel("Rename \(name)")
                    }
                    Spacer(minLength: 4)
                    if connected && !renaming {
                        Label("Connected", systemImage: "checkmark")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .fixedSize()
                    }
                }
                if let subtitle, !renaming {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.top, -3)
                }
                if let best = radios.first {
                    let q = quality(best.rssi)
                    HStack(spacing: 6) {
                        SignalBars(bars: q.bars, color: q.color)
                        Text(q.label).foregroundStyle(q.color)
                        Text("·").foregroundStyle(.secondary)
                        Text(distanceText(estimatedMeters(rssi: best.rssi, band: best.band)))
                        if connected && txRate > 0 {
                            Text("·").foregroundStyle(.secondary)
                            Text("\(Int(txRate)) Mbps").foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                    Text(radios
                        .sorted { $0.band.count < $1.band.count }
                        .map { "\($0.band) \(dBm($0.rssi))" }
                        .joined(separator: "  ·  "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Not in range")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.quaternary.opacity(0.6)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Rename…", action: startRename)
            if !isGateway {
                Button("Forget This Unit", role: .destructive, action: onForget)
            }
        }
    }

    private func startRename() {
        draft = name
        renaming = true
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func finishRename() {
        guard renaming else { return }
        onRename(draft)
        renaming = false
    }
}

struct PanelView: View {
    @ObservedObject var monitor: Monitor
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mesh Wi-Fi").font(.system(size: 13, weight: .semibold))
                Spacer()
                if let ssid = monitor.ssid {
                    Text(ssid).foregroundStyle(.secondary).lineLimit(1)
                }
            }

            if monitor.wifiOff {
                Text("Wi-Fi is turned off.").foregroundStyle(.secondary)
            } else if !monitor.authorized {
                VStack(alignment: .leading, spacing: 6) {
                    Text("macOS only tells apps which access point you're connected to when they have Location access.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Location Services Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            } else if monitor.ssid == nil {
                Text("Not connected to a Wi-Fi network.").foregroundStyle(.secondary)
            } else if monitor.units.isEmpty {
                Text("Looking for access points…").foregroundStyle(.secondary)
            } else {
                ForEach(monitor.visibleUnits) { u in
                    UnitRow(
                        name: monitor.name(of: u),
                        subtitle: monitor.subtitle(of: u),
                        isGateway: u.isGateway,
                        radios: monitor.radios(for: u),
                        connected: monitor.connectedUnit?.id == u.id,
                        txRate: monitor.txRate,
                        onRename: { monitor.rename(u, to: $0) },
                        onForget: { monitor.forget(u) })
                }
                if monitor.hiddenUnitCount > 0 {
                    Text("\(monitor.hiddenUnitCount) more access points on this network")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Distance is estimated from signal strength, so walls make a unit look farther away than it is. Click the pencil to give a unit your own name.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                if monitor.scanning {
                    ProgressView().controlSize(.small)
                    Text("Scanning…").font(.caption).foregroundStyle(.secondary)
                } else if let last = monitor.lastScan {
                    Text("Scanned \(last, style: .relative) ago").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Scan Now") { monitor.scan() }
                    .disabled(monitor.scanning)
            }

            HStack {
                Toggle("Open at Login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        if on {
                            try? SMAppService.mainApp.register()
                        } else {
                            try? SMAppService.mainApp.unregister()
                        }
                    }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 340)
        .environment(\.locale, Locale(identifier: "en_US"))
        .onAppear { monitor.scanIfStale(seconds: 10) }
    }
}

struct MenuLabel: View {
    @ObservedObject var monitor: Monitor

    var body: some View {
        if monitor.wifiOff {
            Image(systemName: "wifi.slash")
        } else if !monitor.authorized {
            Image(systemName: "wifi.exclamationmark")
        } else {
            HStack(spacing: 3) {
                Image(systemName: "wifi.router")
                if let u = monitor.connectedUnit {
                    Text(monitor.shortName(of: u))
                }
            }
        }
    }
}

#if !PREVIEW
@main
struct MeshMonitorApp: App {
    @StateObject private var monitor = Monitor()

    var body: some Scene {
        MenuBarExtra {
            PanelView(monitor: monitor)
        } label: {
            MenuLabel(monitor: monitor)
        }
        .menuBarExtraStyle(.window)
    }
}
#endif
