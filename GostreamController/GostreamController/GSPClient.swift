import Foundation
import Network

nonisolated enum GSPConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case failed(String)

    var label: String {
        switch self {
        case .disconnected: return "未連線"
        case .connecting: return "連線中..."
        case .connected: return "已連線"
        case .failed(let msg): return "連線異常 (\(msg))"
        }
    }

    func localizedLabel(_ lang: ResolvedLanguage) -> String {
        switch self {
        case .disconnected: return L10n.t("conn.disconnected", lang)
        case .connecting: return L10n.t("conn.connecting", lang)
        case .connected: return L10n.t("conn.connected", lang)
        case .failed(let msg): return L10n.connFailed(msg, lang)
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

nonisolated protocol GSPTransport: AnyObject, Sendable {
    var onStateChange: (@Sendable (GSPConnectionState) -> Void)? { get set }
    var onCommandsReceived: (@Sendable ([GSPCommand]) -> Void)? { get set }
    var onError: (@Sendable (String) -> Void)? { get set }
    func connect(host: String, port: UInt16)
    func disconnect()
    func send(_ command: GSPCommand)
}

/// 封裝 Apple Network.framework (NWConnection) 的原生 TCP 客戶端
nonisolated final class GSPClient: GSPTransport, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.gostream.tcpclient", qos: .userInitiated)
    private var connection: NWConnection?
    private let packetBuffer = GSPPacketBuffer()

    var onStateChange: (@Sendable (GSPConnectionState) -> Void)?
    var onCommandsReceived: (@Sendable ([GSPCommand]) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    func connect(host: String, port: UInt16) {
        queue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked()

            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                self.onStateChange?(.failed("無效連接埠 \(port)"))
                return
            }

            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcpOptions)

            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            self.connection = conn
            self.packetBuffer.reset()
            self.onStateChange?(.connecting)

            conn.stateUpdateHandler = { [weak self] newState in
                guard let self else { return }
                switch newState {
                case .ready:
                    self.onStateChange?(.connected)
                    self.receiveNext(on: conn)
                case .waiting(let err):
                    self.onStateChange?(.failed("等待網路: \(err.localizedDescription)"))
                case .failed(let err):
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
            self?.teardownLocked()
            self?.onStateChange?(.disconnected)
        }
    }

    func send(_ command: GSPCommand) {
        queue.async { [weak self] in
            guard let self, let conn = self.connection else { return }
            do {
                let payload = try GSPCodec.encode(command)
                conn.send(content: payload, completion: .contentProcessed { [weak self] error in
                    if let error {
                        self?.onError?("傳送失敗: \(error.localizedDescription)")
                    }
                })
            } catch {
                self.onError?("編碼失敗: \(error.localizedDescription)")
            }
        }
    }

    private func receiveNext(on conn: NWConnection) {
        // NWConnection.receive 為單次接收，完成後必須遞迴呼叫以持續接收 pus 推播
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data, !data.isEmpty {
                let parsed = self.packetBuffer.feed(data)
                if !parsed.errors.isEmpty {
                    for err in parsed.errors {
                        self.onError?(err)
                    }
                }
                if !parsed.commands.isEmpty {
                    self.onCommandsReceived?(parsed.commands)
                }
            }

            if let error {
                self.onStateChange?(.failed(error.localizedDescription))
                self.teardownLocked()
                return
            }

            if isComplete {
                self.onStateChange?(.disconnected)
                self.teardownLocked()
                return
            }

            if self.connection === conn {
                self.receiveNext(on: conn)
            }
        }
    }

    private func teardownLocked() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        packetBuffer.reset()
    }
}
