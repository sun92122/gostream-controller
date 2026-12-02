import SwiftUI
import AVKit
import WebKit
import Observation

enum StreamProtocol: String, CaseIterable, Identifiable {
    case webRTC = "WebRTC (MediaMTX)"
    case hls = "HLS (HTTP)"
    case customWeb = "Custom Web"

    var id: String { rawValue }

    func label(in lang: ResolvedLanguage) -> String {
        switch self {
        case .webRTC: return "WebRTC (MediaMTX)"
        case .hls: return "HLS (HTTP)"
        case .customWeb: return L10n.t("mon.protoCustom", lang)
        }
    }

    var defaultPort: String {
        switch self {
        case .webRTC: return "8889"
        case .hls: return "8888"
        case .customWeb: return "8889"
        }
    }

    var defaultPath: String {
        switch self {
        case .webRTC: return "/multiview"
        case .hls: return "/multiview/index.m3u8"
        case .customWeb: return "/multiview"
        }
    }
}

struct SavedStreamPreset: Codable, Identifiable, Equatable {
    var id: String { urlString }
    let label: String
    let proto: String
    let host: String
    let port: String
    let path: String

    var urlString: String {
        let cleanPath = path.isEmpty ? "" : (path.hasPrefix("/") ? path : "/\(path)")
        let portPart = port.isEmpty ? "" : ":\(port)"
        return "http://\(host)\(portPart)\(cleanPath)"
    }
}

@MainActor
@Observable
final class StreamMonitorState {
    var selectedProtocol: StreamProtocol {
        didSet { UserDefaults.standard.set(selectedProtocol.rawValue, forKey: "stream_proto_v2") }
    }
    var streamHost: String {
        didSet { UserDefaults.standard.set(streamHost, forKey: "stream_host") }
    }
    var streamPort: String {
        didSet { UserDefaults.standard.set(streamPort, forKey: "stream_port") }
    }
    var streamPath: String {
        didSet { UserDefaults.standard.set(streamPath, forKey: "stream_path") }
    }
    var isPlaying: Bool = false
    var isMuted: Bool = true
    var showConfigSidebar: Bool = true
    var statusText: String = ""
    var reloadToken: UUID = UUID()
    var savedPresets: [SavedStreamPreset] = []

    var player: AVPlayer?

    /// 正規化後的 MediaMTX 串流路徑（自動移除誤填的 /whip、/whep 或 /index.m3u8）
    private var normalizedBasePath: String {
        var p = streamPath.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["/whip", "/whep", "/index.m3u8"] {
            if p.lowercased().hasSuffix(suffix) {
                p = String(p.dropLast(suffix.count))
            }
        }
        p = p.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return p.isEmpty ? "multiview" : p
    }

    var composedURLString: String {
        let h = streamHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = streamPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let portPart = p.isEmpty ? "" : ":\(p)"

        switch selectedProtocol {
        case .webRTC:
            // MediaMTX 觀看頁為 http://<IP>:8889/<path>（相容 OBS WHIP 與 FFmpeg 推流）
            return "http://\(h)\(portPart)/\(normalizedBasePath)"
        case .hls:
            let rawPath = streamPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if rawPath.lowercased().hasSuffix(".m3u8") {
                let clean = rawPath.hasPrefix("/") ? rawPath : "/\(rawPath)"
                return "http://\(h)\(portPart)\(clean)"
            }
            return "http://\(h)\(portPart)/\(normalizedBasePath)/index.m3u8"
        case .customWeb:
            let rawPath = streamPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanPath = rawPath.isEmpty ? "" : (rawPath.hasPrefix("/") ? rawPath : "/\(rawPath)")
            return "http://\(h)\(portPart)\(cleanPath)"
        }
    }

    var obsWhipURLString: String {
        let h = streamHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = streamPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let portPart = p.isEmpty ? ":8889" : ":\(p)"
        return "http://\(h)\(portPart)/\(normalizedBasePath)/whip"
    }

    var ffmpegRtspURLString: String {
        "rtsp://127.0.0.1:8554/\(normalizedBasePath)"
    }

    init() {
        if let rawProto = UserDefaults.standard.string(forKey: "stream_proto_v2"),
           let p = StreamProtocol(rawValue: rawProto) {
            self.selectedProtocol = p
        } else {
            self.selectedProtocol = .webRTC
        }
        self.streamHost = UserDefaults.standard.string(forKey: "stream_host") ?? "192.168.1.100"
        self.streamPort = UserDefaults.standard.string(forKey: "stream_port") ?? "8889"
        self.streamPath = UserDefaults.standard.string(forKey: "stream_path") ?? "/multiview"

        if let data = UserDefaults.standard.data(forKey: "stream_presets"),
           let decoded = try? JSONDecoder().decode([SavedStreamPreset].self, from: data) {
            self.savedPresets = decoded
        }
    }

    func applyProtocolDefaults(_ proto: StreamProtocol) {
        selectedProtocol = proto
        streamPort = proto.defaultPort
        if streamPath.isEmpty ||
           streamPath == "/multiview" ||
           streamPath == "/multiview/index.m3u8" ||
           streamPath == "/live/stream" ||
           streamPath == "/live/stream/index.m3u8" {
            streamPath = proto.defaultPath
        }
    }

    func startPlayback() {
        let trimmedHost = streamHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return }
        streamHost = trimmedHost

        guard let url = URL(string: composedURLString) else { return }

        saveCurrentPreset()

        switch selectedProtocol {
        case .hls:
            let item = AVPlayerItem(url: url)
            let avPlayer = AVPlayer(playerItem: item)
            avPlayer.isMuted = isMuted
            avPlayer.play()
            self.player = avPlayer
            self.isPlaying = true
            self.statusText = composedURLString
        case .webRTC, .customWeb:
            self.player?.pause()
            self.player = nil
            self.reloadToken = UUID()
            self.isPlaying = true
            self.statusText = composedURLString
        }
    }

    func stopPlayback() {
        player?.pause()
        player = nil
        isPlaying = false
        statusText = ""
    }

    func toggleMute() {
        isMuted.toggle()
        player?.isMuted = isMuted
    }

    func saveCurrentPreset() {
        let preset = SavedStreamPreset(
            label: "\(selectedProtocol.rawValue) · \(streamHost)",
            proto: selectedProtocol.rawValue,
            host: streamHost,
            port: streamPort,
            path: streamPath
        )
        savedPresets.removeAll { $0.id == preset.id }
        savedPresets.insert(preset, at: 0)
        if savedPresets.count > 5 {
            savedPresets.removeLast(savedPresets.count - 5)
        }
        if let encoded = try? JSONEncoder().encode(savedPresets) {
            UserDefaults.standard.set(encoded, forKey: "stream_presets")
        }
    }

    func loadPreset(_ preset: SavedStreamPreset) {
        if let p = StreamProtocol(rawValue: preset.proto) {
            selectedProtocol = p
        }
        streamHost = preset.host
        streamPort = preset.port
        streamPath = preset.path
        startPlayback()
    }

    func removePreset(_ preset: SavedStreamPreset) {
        savedPresets.removeAll { $0.id == preset.id }
        if let encoded = try? JSONEncoder().encode(savedPresets) {
            UserDefaults.standard.set(encoded, forKey: "stream_presets")
        }
    }
}

struct StreamMonitorView: View {
    @Environment(\.resolvedLanguage) private var lang
    @State private var monitor = StreamMonitorState()
    @State private var activeInput: TactileInputRequest?

    var body: some View {
        HStack(spacing: 14) {
            monitorCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if monitor.showConfigSidebar {
                configSidebar
                    .frame(width: 330)
            }
        }
        .padding(14)
        .background(Color(red: 0.06, green: 0.07, blue: 0.09))
        .sheet(item: $activeInput) { req in
            TactileInputSheet(request: req)
                .environment(\.resolvedLanguage, lang)
                .presentationDetents([.medium, .large])
        }
    }

    private var monitorCanvas: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.black)

            if monitor.isPlaying {
                switch monitor.selectedProtocol {
                case .hls:
                    if let player = monitor.player {
                        VideoPlayer(player: player)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                case .webRTC, .customWeb:
                    if let url = URL(string: monitor.composedURLString) {
                        InlineStreamWebView(
                            url: url,
                            reloadToken: monitor.reloadToken,
                            onStatusChange: { msg in
                                monitor.statusText = msg
                            }
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "rectangle.grid.2x2")
                        .font(.system(size: 38))
                        .foregroundStyle(Color.secondary)
                    Text(L10n.t("mon.title", lang))
                        .font(.headline)
                        .foregroundStyle(Color.white)
                    Text(monitor.statusText.isEmpty ? L10n.t("mon.idle", lang) : monitor.statusText)
                        .font(.caption.monospaced())
                        .foregroundStyle(Color.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            }

            VStack {
                HStack {
                    if monitor.isPlaying {
                        HStack(spacing: 6) {
                            Circle().fill(.green).frame(width: 8, height: 8)
                            Text(monitor.selectedProtocol.label(in: lang))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.68))
                        .clipShape(Capsule())
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        if monitor.isPlaying {
                            Button {
                                monitor.startPlayback()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .padding(7)
                                    .background(Color.black.opacity(0.68))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }

                        if monitor.selectedProtocol == .hls && monitor.isPlaying {
                            Button {
                                monitor.toggleMute()
                            } label: {
                                Image(systemName: monitor.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .padding(7)
                                    .background(Color.black.opacity(0.68))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                monitor.showConfigSidebar.toggle()
                            }
                        } label: {
                            Image(systemName: monitor.showConfigSidebar ? "sidebar.right" : "slider.horizontal.3")
                                .padding(7)
                                .background(Color.black.opacity(0.68))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundStyle(Color.white)
                }
                .padding(10)
                Spacer()
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(white: 0.22), lineWidth: 1)
        )
    }

    private var configSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.t("mon.configTitle", lang))
                    .font(.headline)

                Picker("Protocol", selection: Binding(
                    get: { monitor.selectedProtocol },
                    set: { monitor.applyProtocolDefaults($0) }
                )) {
                    ForEach(StreamProtocol.allCases) { proto in
                        Text(proto.label(in: lang)).tag(proto)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("mon.hostLabel", lang))
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                        TactileValueField(
                            placeholder: "192.168.1.100",
                            value: monitor.streamHost
                        ) {
                            activeInput = TactileInputRequest(mode: .ipAddress, initialValue: monitor.streamHost) { newValue in
                                monitor.streamHost = newValue
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Port")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                        TactileValueField(
                            placeholder: "8889",
                            value: monitor.streamPort
                        ) {
                            activeInput = TactileInputRequest(mode: .port, initialValue: monitor.streamPort) { newValue in
                                monitor.streamPort = newValue
                            }
                        }
                        .frame(width: 86)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("mon.pathLabel", lang))
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                    TactileValueField(
                        placeholder: "/multiview",
                        value: monitor.streamPath
                    ) {
                        activeInput = TactileInputRequest(mode: .streamPath, initialValue: monitor.streamPath) { newValue in
                            monitor.streamPath = newValue
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.watchURL(monitor.composedURLString, lang))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(2)
                    if monitor.selectedProtocol == .webRTC {
                        Text("OBS WHIP: \(monitor.obsWhipURLString)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color.cyan)
                            .lineLimit(2)
                        Text("FFmpeg:   \(monitor.ffmpegRtspURLString)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color.green.opacity(0.85))
                            .lineLimit(2)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        monitor.startPlayback()
                    } label: {
                        Label(
                            monitor.isPlaying ? L10n.t("mon.reload", lang) : L10n.t("mon.start", lang),
                            systemImage: "play.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)

                    Button(L10n.t("mon.stop", lang)) {
                        monitor.stopPlayback()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!monitor.isPlaying)
                }

                if !monitor.savedPresets.isEmpty {
                    Divider()
                    Text(L10n.t("mon.recentStreams", lang))
                        .font(.caption.bold())
                        .foregroundStyle(Color.secondary)

                    VStack(spacing: 6) {
                        ForEach(monitor.savedPresets) { preset in
                            HStack(spacing: 6) {
                                Button {
                                    monitor.loadPreset(preset)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(preset.label)
                                            .font(.caption.bold())
                                            .foregroundStyle(Color.white)
                                        Text(preset.urlString)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(Color.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    monitor.removePreset(preset)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2)
                                        .foregroundStyle(Color.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(8)
                            .background(Color(red: 0.08, green: 0.09, blue: 0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
            }
            .padding(14)
        }
        .background(Color(red: 0.11, green: 0.13, blue: 0.17))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct InlineStreamWebView: UIViewRepresentable {
    let url: URL
    let reloadToken: UUID
    let onStatusChange: @MainActor (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onStatusChange: onStatusChange)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        context.coordinator.lastURL = url
        context.coordinator.lastReloadToken = reloadToken
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastURL != url || context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastURL = url
            context.coordinator.lastReloadToken = reloadToken
            uiView.load(URLRequest(url: url))
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastURL: URL?
        var lastReloadToken: UUID?
        let onStatusChange: @MainActor (String) -> Void

        init(onStatusChange: @MainActor @escaping (String) -> Void) {
            self.onStatusChange = onStatusChange
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onStatusChange("")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onStatusChange(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onStatusChange(error.localizedDescription)
        }
    }
}
