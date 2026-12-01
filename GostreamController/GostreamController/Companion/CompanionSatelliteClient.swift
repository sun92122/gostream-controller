import Foundation
import Network

nonisolated enum CompanionSatelliteState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected(version: String)
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

nonisolated struct CompanionSatelliteKeyUpdate: Sendable {
    let keyIndex: Int
    let location: String?
    let keyType: String?
    let pressed: Bool?
    let colorHex: String?
    let textColorHex: String?
    let fontSize: Int?
    let text: String?
    let bitmapData: Data?
}

/// 實作 Bitfocus Companion Satellite TCP 協定（預設 Port 16622）
/// 握手：BEGIN -> ADD-DEVICE -> 接收 KEY-STATE 即時按鍵與圖示推播 -> 送出 KEY-PRESS / KEY-ROTATE
nonisolated final class CompanionSatelliteClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.duetpad.companion.satellite", qos: .userInitiated)
    private var connection: NWConnection?
    private var pingTimer: DispatchSourceTimer?
    private var lineBuffer = Data()

    private var currentDeviceId: String = "duetpad-ipad"
    private var currentProductName: String = "DuetPad iPad"
    private var currentKeysTotal: Int = 32
    private var currentKeysPerRow: Int = 8
    private var serverVersion: String = "Companion"
    private var hasRegisteredDevice: Bool = false

    var onStateChange: (@Sendable (CompanionSatelliteState) -> Void)?
    var onKeyState: (@Sendable (CompanionSatelliteKeyUpdate) -> Void)?
    var onLog: (@Sendable (String, String, Bool) -> Void)? // (direction, message, isSuccess)

    func connect(
        host: String,
        port: UInt16,
        deviceId: String,
        productName: String = "DuetPad iPad",
        keysTotal: Int,
        keysPerRow: Int
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked()

            self.currentDeviceId = deviceId
            self.currentProductName = productName
            self.currentKeysTotal = max(1, keysTotal)
            self.currentKeysPerRow = max(1, keysPerRow)
            self.hasRegisteredDevice = false
            self.serverVersion = "Companion"

            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                self.onStateChange?(.failed("Invalid port \(port)"))
                return
            }

            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            tcpOptions.connectionTimeout = 4
            let params = NWParameters(tls: nil, tcp: tcpOptions)

            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            self.connection = conn
            self.lineBuffer.removeAll(keepingCapacity: false)
            self.onStateChange?(.connecting)

            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.onLog?("SAT-RX", "TCP connected to \(host):\(port)", true)
                    self.receiveNext(on: conn)
                case .waiting(let err):
                    self.onStateChange?(.failed(err.localizedDescription))
                case .failed(let err):
                    self.onLog?("SAT-RX", "TCP failed: \(err.localizedDescription)", false)
                    self.onStateChange?(.failed(err.localizedDescription))
                    self.teardownLocked()
                case .cancelled:
                    self.onStateChange?(.disconnected)
                default:
                    break
                }
            }

            conn.start(queue: self.queue)
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            if let conn = self.connection, self.hasRegisteredDevice {
                self.sendLineLocked("QUIT", on: conn)
            }
            self.teardownLocked()
            self.onStateChange?(.disconnected)
        }
    }

    func updateSurfaceLayout(keysTotal: Int, keysPerRow: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            let nextTotal = max(1, keysTotal)
            let nextPerRow = max(1, keysPerRow)
            guard nextTotal != self.currentKeysTotal || nextPerRow != self.currentKeysPerRow else { return }
            self.currentKeysTotal = nextTotal
            self.currentKeysPerRow = nextPerRow

            guard let conn = self.connection, self.hasRegisteredDevice else { return }
            self.sendLineLocked("REMOVE-DEVICE DEVICEID=\(self.currentDeviceId)", on: conn)
            self.sendAddDeviceLocked(on: conn)
        }
    }

    func sendKeyPress(keyIndex: Int, pressed: Bool) {
        queue.async { [weak self] in
            guard let self, let conn = self.connection, self.hasRegisteredDevice else { return }
            let line = "KEY-PRESS DEVICEID=\(self.currentDeviceId) KEY=\(keyIndex) PRESSED=\(pressed ? "true" : "false")"
            self.sendLineLocked(line, on: conn)
            self.onLog?("SAT-TX", line, true)
        }
    }

    func sendKeyRotate(keyIndex: Int, direction: Int) {
        queue.async { [weak self] in
            guard let self, let conn = self.connection, self.hasRegisteredDevice else { return }
            let dir = direction >= 0 ? 1 : -1
            let line = "KEY-ROTATE DEVICEID=\(self.currentDeviceId) KEY=\(keyIndex) DIRECTION=\(dir)"
            self.sendLineLocked(line, on: conn)
            self.onLog?("SAT-TX", line, true)
        }
    }

    // MARK: - Private Networking

    private func sendAddDeviceLocked(on conn: NWConnection) {
        let escapedName = currentProductName.replacingOccurrences(of: "\"", with: "")
        let cmd = "ADD-DEVICE DEVICEID=\(currentDeviceId) PRODUCT_NAME=\"\(escapedName)\" KEYS_TOTAL=\(currentKeysTotal) KEYS_PER_ROW=\(currentKeysPerRow) BITMAPS=72 COLORS=hex TEXT=true TEXT_STYLE=true"
        sendLineLocked(cmd, on: conn)
        onLog?("SAT-TX", cmd, true)
    }

    private func sendLineLocked(_ line: String, on conn: NWConnection) {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error {
                self?.onLog?("SAT-TX", "Send error: \(error.localizedDescription)", false)
            }
        })
    }

    private func startPingTimerLocked(on conn: NWConnection) {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [weak self, weak conn] in
            guard let self, let conn, self.connection === conn, self.hasRegisteredDevice else { return }
            self.sendLineLocked("PING", on: conn)
        }
        pingTimer = timer
        timer.resume()
    }

    private func teardownLocked() {
        pingTimer?.cancel()
        pingTimer = nil
        hasRegisteredDevice = false
        if let conn = connection {
            conn.stateUpdateHandler = nil
            conn.cancel()
        }
        connection = nil
        lineBuffer.removeAll(keepingCapacity: false)
    }

    private func receiveNext(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data, !data.isEmpty {
                self.lineBuffer.append(data)
                self.drainLinesLocked(on: conn)
            }

            if let error {
                self.onLog?("SAT-RX", "Receive error: \(error.localizedDescription)", false)
                self.onStateChange?(.failed(error.localizedDescription))
                self.teardownLocked()
                return
            }

            if isComplete {
                self.onLog?("SAT-RX", "Server closed Satellite connection", false)
                self.onStateChange?(.disconnected)
                self.teardownLocked()
                return
            }

            if self.connection === conn {
                self.receiveNext(on: conn)
            }
        }
    }

    private func drainLinesLocked(on conn: NWConnection) {
        let newlineByte: UInt8 = 0x0A
        while let newlineRange = lineBuffer.firstRange(of: Data([newlineByte])) {
            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<newlineRange.lowerBound)
            lineBuffer.removeSubrange(lineBuffer.startIndex...newlineRange.lowerBound)

            guard let rawLine = String(data: lineData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawLine.isEmpty else { continue }
            handleLineLocked(rawLine, on: conn)
        }
    }

    private func handleLineLocked(_ line: String, on conn: NWConnection) {
        let tokens = Self.tokenizeLine(line)
        guard let cmd = tokens.first?.uppercased() else { return }
        let args = Self.parseArguments(Array(tokens.dropFirst()))

        switch cmd {
        case "BEGIN":
            if let ver = args["COMPANIONVERSION"], !ver.isEmpty {
                serverVersion = ver
            }
            onLog?("SAT-RX", line, true)
            sendAddDeviceLocked(on: conn)

        case "ADD-DEVICE":
            if tokens.dropFirst().first?.uppercased() == "OK" {
                hasRegisteredDevice = true
                startPingTimerLocked(on: conn)
                onLog?("SAT-RX", line, true)
                onStateChange?(.connected(version: serverVersion))
            } else {
                let errMsg = args["MESSAGE"] ?? line
                onLog?("SAT-RX", line, false)
                onStateChange?(.failed(errMsg))
            }

        case "PING":
            sendLineLocked("PONG", on: conn)

        case "PONG":
            break

        case "KEY-STATE":
            guard let keyStr = args["KEY"], let keyIndex = Int(keyStr) else { return }
            let pressedVal: Bool?
            if let rawP = args["PRESSED"]?.lowercased() {
                pressedVal = (rawP == "1" || rawP == "true" || rawP == "yes")
            } else {
                pressedVal = nil
            }

            var decodedText: String?
            if let b64Text = args["TEXT"] {
                if b64Text.isEmpty {
                    decodedText = ""
                } else if let data = Data(base64Encoded: b64Text),
                          let utf8 = String(data: data, encoding: .utf8) {
                    decodedText = utf8
                } else {
                    decodedText = b64Text
                }
            }

            var bmpData: Data?
            if let rawBmp = args["BITMAP"], !rawBmp.isEmpty {
                let cleanB64: String
                if let commaIdx = rawBmp.firstIndex(of: ","), rawBmp.hasPrefix("data:") {
                    cleanB64 = String(rawBmp[rawBmp.index(after: commaIdx)...])
                } else {
                    cleanB64 = rawBmp
                }
                bmpData = Data(base64Encoded: cleanB64)
            }

            let update = CompanionSatelliteKeyUpdate(
                keyIndex: keyIndex,
                location: args["LOCATION"],
                keyType: args["TYPE"],
                pressed: pressedVal,
                colorHex: args["COLOR"] ?? args["BGCOLOR"],
                textColorHex: args["TEXTCOLOR"],
                fontSize: args["FONT_SIZE"].flatMap(Int.init),
                text: decodedText,
                bitmapData: bmpData
            )
            onKeyState?(update)

        default:
            onLog?("SAT-RX", line, true)
        }
    }

    // MARK: - Line Tokenizer (支援 KEY="VALUE WITH SPACES")

    private static func tokenizeLine(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        var escapeNext = false

        for ch in line {
            if escapeNext {
                current.append(ch)
                escapeNext = false
                continue
            }
            if ch == "\\" && inQuotes {
                escapeNext = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                continue
            }
            if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func parseArguments(_ tokens: [String]) -> [String: String] {
        var dict: [String: String] = [:]
        for tok in tokens {
            guard let eq = tok.firstIndex(of: "=") else { continue }
            let key = String(tok[..<eq]).uppercased()
            let val = String(tok[tok.index(after: eq)...])
            dict[key] = val
        }
        return dict
    }
}
