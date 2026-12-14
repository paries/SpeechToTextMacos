import AppKit
import CoreImage.CIFilterBuiltins
import Foundation
import Network
import Observation
import SystemConfiguration

/// A tiny HTTP server on the local network so a phone can start, stop and clear the transcript.
///
/// `GET /` serves the remote-control page. Everything under `/api/` needs the PIN, sent as an
/// `X-PIN` header or a `pin` query parameter (handy for iPhone Shortcuts):
/// - `GET /api/status`
/// - `POST /api/start`, `/api/stop`, `/api/toggle`, `/api/clear` (GET also accepted)
@MainActor
@Observable
final class RemoteServer {
    enum Status: Equatable {
        case off
        case starting
        case running
        case failed(String)
    }

    static let port: UInt16 = 8080
    /// Wrong PINs allowed from one address before it's locked out for `lockoutDuration`.
    private static let maxFailedAttempts = 5
    private static let lockoutDuration: TimeInterval = 60
    private static let maxRequestSize = 16 * 1024

    private(set) var status: Status = .off
    /// IPv4 addresses of this Mac on Wi-Fi/Ethernet, refreshed when the network changes.
    private(set) var addresses: [String] = []

    var isEnabled: Bool = UserDefaults.standard.bool(forKey: "remoteEnabled") {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: "remoteEnabled")
            isEnabled ? start() : stop()
        }
    }

    private(set) var pin: String

    private let transcriber: Transcriber
    private var listener: NWListener?
    private let pathMonitor = NWPathMonitor()
    private var failedAttempts: [String: FailedAttempts] = [:]

    private struct FailedAttempts {
        var count = 0
        var lockedUntil: Date?
    }

    init(transcriber: Transcriber) {
        self.transcriber = transcriber
        if let saved = UserDefaults.standard.string(forKey: "remotePIN"), !saved.isEmpty {
            pin = saved
        } else {
            pin = Self.randomPIN()
            UserDefaults.standard.set(pin, forKey: "remotePIN")
        }

        addresses = Self.localIPv4Addresses()
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            MainActor.assumeIsolated { self?.addresses = Self.localIPv4Addresses() }
        }
        pathMonitor.start(queue: .main)

        if isEnabled { start() }
    }

    /// Makes a new PIN; phones using the old one will be asked for the new one.
    func regeneratePIN() {
        pin = Self.randomPIN()
        UserDefaults.standard.set(pin, forKey: "remotePIN")
        failedAttempts = [:]
    }

    /// The address to open on the phone, e.g. `http://192.168.1.20:8080`.
    var primaryURL: String {
        "http://\(addresses.first ?? localHostName ?? "localhost"):\(Self.port)"
    }

    /// The Mac's Bonjour name, e.g. `Stage-Mac.local`, which also works on most networks.
    var localHostName: String? {
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { "\($0).local" }
    }

    /// QR code that opens the remote and fills in the PIN. The PIN rides in the `#fragment`,
    /// which the browser keeps to itself and never sends over the network.
    func qrCode() -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data("\(primaryURL)/#pin=\(pin)".utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else {
            return nil
        }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    // MARK: - Listener

    private func start() {
        guard listener == nil else { return }
        status = .starting
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: Self.port)!)
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.listenerStateChanged(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        status = .off
    }

    private func listenerStateChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            status = .running
        case .failed(let error):
            listener?.cancel()
            listener = nil
            if case .posix(.EADDRINUSE) = error {
                status = .failed("Port \(Self.port) is already in use by another app.")
            } else {
                status = .failed(error.localizedDescription)
            }
        default:
            break
        }
    }

    // MARK: - HTTP

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        // Drop clients that connect and never finish sending a request.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { connection.cancel() }
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxRequestSize) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { connection.cancel(); return }
                var buffer = buffer
                if let data { buffer.append(data) }
                if let request = HTTPRequest(parsing: buffer) {
                    self.handle(request, on: connection)
                } else if error != nil || isComplete || buffer.count > Self.maxRequestSize {
                    connection.cancel()
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private func handle(_ request: HTTPRequest, on connection: NWConnection) {
        if request.path == "/" || request.path == "/index.html" {
            guard request.method == "GET" else { return send(405, "Method Not Allowed", on: connection) }
            return send(200, "OK", type: "text/html; charset=utf-8", body: Data(RemotePage.html.utf8), on: connection)
        }

        guard request.path.hasPrefix("/api/") else { return send(404, "Not Found", on: connection) }
        guard request.method == "GET" || request.method == "POST" else {
            return send(405, "Method Not Allowed", on: connection)
        }

        let client = Self.clientKey(for: connection)
        if let until = failedAttempts[client]?.lockedUntil, until > .now {
            return send(429, "Too Many Requests", on: connection)
        }
        guard (request.headers["x-pin"] ?? request.query["pin"]) == pin else {
            recordFailedAttempt(from: client)
            return send(401, "Unauthorized", on: connection)
        }
        failedAttempts[client] = nil

        switch request.path {
        case "/api/status":
            break
        case "/api/start":
            if !transcriber.isRunning { startListening() }
        case "/api/stop":
            if transcriber.isRunning { Task { await transcriber.stop() } }
        case "/api/toggle":
            if transcriber.isRunning {
                Task { await transcriber.stop() }
            } else {
                startListening()
            }
        case "/api/clear":
            transcriber.clear()
        case "/api/newline":
            transcriber.insertLineBreak(count: 3)
        default:
            return send(404, "Not Found", on: connection)
        }
        sendStatus(on: connection)
    }

    /// Starts from the phone on a fresh paragraph, so each remote session reads as its own block.
    private func startListening() {
        transcriber.startNewParagraph()
        Task { await transcriber.start() }
    }

    private func recordFailedAttempt(from client: String) {
        var attempts = failedAttempts[client] ?? FailedAttempts()
        attempts.count += 1
        if attempts.count >= Self.maxFailedAttempts {
            attempts = FailedAttempts(count: 0, lockedUntil: .now + Self.lockoutDuration)
        }
        failedAttempts[client] = attempts
    }

    private struct StatusPayload: Encodable {
        let state: String
        let message: String?
        let running: Bool
        let listening: Bool
        let level: Float
        let text: String
    }

    private func sendStatus(on connection: NWConnection) {
        let (state, message): (String, String?) = switch transcriber.state {
        case .idle: ("idle", nil)
        case .preparing(let text): ("preparing", text)
        case .listening: ("listening", nil)
        case .stopping: ("stopping", nil)
        case .failed(let text): ("failed", text)
        }
        let payload = StatusPayload(
            state: state,
            message: message,
            running: transcriber.isRunning,
            listening: transcriber.state == .listening,
            level: transcriber.state == .listening ? transcriber.level : 0,
            // Just the tail, so the phone can confirm what's on screen without downloading it all.
            text: String((transcriber.finalizedText + transcriber.volatileText).suffix(400))
        )
        let body = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
        send(200, "OK", type: "application/json", body: body, on: connection)
    }

    private func send(_ code: Int, _ reason: String, on connection: NWConnection) {
        let body = Data("{\"error\":\"\(reason)\"}".utf8)
        send(code, reason, type: "application/json", body: body, on: connection)
    }

    private func send(_ code: Int, _ reason: String, type: String, body: Data, on connection: NWConnection) {
        let header = """
            HTTP/1.1 \(code) \(reason)\r
            Content-Type: \(type)\r
            Content-Length: \(body.count)\r
            Cache-Control: no-store\r
            Connection: close\r
            \r

            """
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Helpers

    private static func randomPIN() -> String {
        String(format: "%04d", Int.random(in: 0...9999))
    }

    private static func clientKey(for connection: NWConnection) -> String {
        if case .hostPort(let host, _) = connection.endpoint { return "\(host)" }
        return "unknown"
    }

    private static func localIPv4Addresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        var result: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            // en* is Wi-Fi/Ethernet; bridge* appears when Internet Sharing is on.
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            // Self-assigned addresses mean there's no real network; they'd only confuse.
            if !ip.hasPrefix("169.254.") { result.append(ip) }
        }
        return result
    }
}

/// Just enough HTTP/1.1 parsing for our own page and API.
private struct HTTPRequest {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]

    /// Returns nil until the whole request (headers and any body) has arrived.
    init?(parsing data: Data) {
        guard let headerEnd = data.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerText = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self)
        var lines = headerText.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // Wait for the body too, so the client isn't cut off mid-send when we close the connection.
        let bodyLength = Int(headers["content-length"] ?? "") ?? 0
        guard data.count - headerEnd.upperBound >= bodyLength else { return nil }

        let components = URLComponents(string: String(requestLine[1]))
        method = String(requestLine[0]).uppercased()
        path = components?.path ?? "/"
        query = Dictionary(
            (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        self.headers = headers
    }
}
