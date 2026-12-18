import Darwin
import Foundation

public enum SnipIpcCommand: String, Codable, Sendable {
    case activate
    case captureRect
    case captureFullscreen
}

public enum SnipIpc {
    public static func defaultSocketPath() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("MacSnip", isDirectory: true)
            .appendingPathComponent("ipc.sock")
    }

    public static func trySend(_ command: SnipIpcCommand, socketURL: URL = defaultSocketPath()) -> Bool {
        guard let data = try? JSONEncoder().encode(command) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketURL.path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else { return false }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                for i in 0..<pathBytes.count {
                    cPtr[i] = CChar(bitPattern: pathBytes[i])
                }
                cPtr[pathBytes.count] = 0
            }
        }

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard res == 0 else { return false }

        return data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }
}

public final class SnipIpcServer: @unchecked Sendable {
    private let socketURL: URL
    private let stateLock = NSLock()
    private var listenFd: Int32 = -1
    private var running = false
    private let onCommand: @Sendable (SnipIpcCommand) -> Void

    public init(socketURL: URL = SnipIpc.defaultSocketPath(), onCommand: @escaping @Sendable (SnipIpcCommand) -> Void) {
        self.socketURL = socketURL
        self.onCommand = onCommand
    }

    public func start() {
        stop()

        let dir = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketURL.path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            Darwin.close(fd)
            return
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                for i in 0..<pathBytes.count {
                    cPtr[i] = CChar(bitPattern: pathBytes[i])
                }
                cPtr[pathBytes.count] = 0
            }
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            return
        }
        chmod(socketURL.path, 0o600)

        stateLock.lock()
        listenFd = fd
        running = true
        stateLock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            while let self = self {
                self.stateLock.lock()
                let isRunning = self.running
                let currentFd = self.listenFd
                self.stateLock.unlock()
                guard isRunning, currentFd >= 0 else { break }

                let client = Darwin.accept(currentFd, nil, nil)
                if client < 0 {
                    self.stateLock.lock()
                    let stillRunning = self.running
                    self.stateLock.unlock()
                    if !stillRunning { break }
                    continue
                }
                var tv = timeval(tv_sec: 2, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

                var buf = [UInt8](repeating: 0, count: 1024)
                var payload = Data()
                while payload.count < 8192 {
                    let n = Darwin.read(client, &buf, buf.count)
                    if n <= 0 { break }
                    payload.append(contentsOf: buf[0..<n])
                }
                Darwin.close(client)
                if let cmd = try? JSONDecoder().decode(SnipIpcCommand.self, from: payload) {
                    self.onCommand(cmd)
                }
            }
        }
    }

    public func stop() {
        stateLock.lock()
        running = false
        let fdToClose = listenFd
        listenFd = -1
        stateLock.unlock()

        if fdToClose >= 0 {
            Darwin.shutdown(fdToClose, SHUT_RDWR)
            Darwin.close(fdToClose)
        }
        unlink(socketURL.path)
    }

    deinit {
        stop()
    }
}
