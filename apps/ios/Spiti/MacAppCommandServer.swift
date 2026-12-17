#if targetEnvironment(macCatalyst)
import Darwin
import Foundation
import UIKit

enum MacAppCommandParam: Codable, Equatable, Sendable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let intValue = try? container.decode(Int.self) {
            self = .int(intValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported MacAppCommandParam value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }
}

struct MacAppCommandRequest: Codable, Equatable, Sendable {
    let command: String
    let params: [String: MacAppCommandParam]?
}

struct MacAppCommandResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let error: String?

    static let success = MacAppCommandResponse(ok: true, error: nil)

    static func failure(_ message: String) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: false, error: message)
    }
}

/// Local Unix-domain socket command server for the Mac Catalyst app.
/// Listens inside the app's sandbox container (`tmp/spiti.sock`) with 0600 permissions
/// and dispatches newline-delimited JSON commands to the running app instance.
final class MacAppCommandServer: @unchecked Sendable {
    static let shared = MacAppCommandServer()

    static var defaultSocketPath: String {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("tmp/spiti.sock")
            .path
    }

    private let lock = NSLock()
    private let acceptQueue = DispatchQueue(label: "app.pfer.spiti.command-server", qos: .userInitiated)
    private var listenFD: Int32 = -1
    private var activeSocketPath: String?
    private var commandHandler: (@MainActor (MacAppCommandRequest) async -> MacAppCommandResponse)?

    init() {}

    deinit {
        stop()
    }

    @discardableResult
    func start(
        socketPath: String = defaultSocketPath,
        handler: @escaping @MainActor (MacAppCommandRequest) async -> MacAppCommandResponse
    ) -> Bool {
        lock.lock()
        commandHandler = handler
        if listenFD >= 0 {
            lock.unlock()
            return true
        }
        lock.unlock()

        let parentURL = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < maxPathLen else {
            return false
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathBytes.enumerated() {
                raw[index] = byte
            }
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        var nosigpipe: Int32 = 1
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &nosigpipe,
            socklen_t(MemoryLayout<Int32>.size)
        )

        _ = Darwin.unlink(socketPath)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            return false
        }
        _ = Darwin.chmod(socketPath, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            _ = Darwin.unlink(socketPath)
            return false
        }

        lock.lock()
        listenFD = fd
        activeSocketPath = socketPath
        lock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
        return true
    }

    func stop() {
        lock.lock()
        let fd = listenFD
        let path = activeSocketPath
        listenFD = -1
        activeSocketPath = nil
        lock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        if let path {
            _ = Darwin.unlink(path)
        }
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            var nosigpipe: Int32 = 1
            _ = Darwin.setsockopt(
                clientFD,
                SOL_SOCKET,
                SO_NOSIGPIPE,
                &nosigpipe,
                socklen_t(MemoryLayout<Int32>.size)
            )
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            _ = Darwin.setsockopt(
                clientFD,
                SOL_SOCKET,
                SO_RCVTIMEO,
                &timeout,
                socklen_t(MemoryLayout<timeval>.size)
            )
            Task.detached(priority: .userInitiated) { [weak self] in
                await self?.handleClient(clientFD)
            }
        }
    }

    private func handleClient(_ clientFD: Int32) async {
        defer { Darwin.close(clientFD) }

        let maxBytes = 64 * 1024
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < maxBytes {
            let n = Darwin.read(clientFD, &chunk, chunk.count)
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
                if buffer.contains(0x0A) { break }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }

        let lineData: Data = {
            if let nl = buffer.firstIndex(of: 0x0A) {
                return buffer[..<nl]
            }
            return buffer
        }()

        let response: MacAppCommandResponse
        do {
            let request = try JSONDecoder().decode(MacAppCommandRequest.self, from: lineData)
            lock.lock()
            let handler = commandHandler
            lock.unlock()
            if let handler {
                response = await handler(request)
            } else {
                response = .failure("App command handler is not ready.")
            }
        } catch {
            response = .failure("Invalid command payload: \(error.localizedDescription)")
        }

        if var encoded = try? JSONEncoder().encode(response) {
            encoded.append(0x0A)
            encoded.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < encoded.count {
                    let n = Darwin.write(clientFD, base.advanced(by: written), encoded.count - written)
                    if n > 0 {
                        written += n
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
            }
        }
    }

    @MainActor
    static func activateApplication() {
        guard let nsAppClass = NSClassFromString("NSApplication") as? NSObject.Type else { return }
        let sharedSel = NSSelectorFromString("sharedApplication")
        guard nsAppClass.responds(to: sharedSel),
              let sharedApp = nsAppClass.perform(sharedSel)?.takeUnretainedValue()
        else {
            return
        }
        let activateSel = NSSelectorFromString("activateIgnoringOtherApps:")
        guard let imp = (sharedApp as AnyObject).method?(for: activateSel) else { return }
        typealias ActivateFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(imp, to: ActivateFn.self)
        fn(sharedApp, activateSel, true)
    }
}
#endif
