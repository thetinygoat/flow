import Foundation

/// Accepts connections from `flw` on a Unix socket and hands every event it
/// reads to `deliver` on the main queue. Each client is read separately, so a
/// slow or broken one never holds up the others.
final class AgentSocketListener {
    /// Longer lines are not events `flw` would send, so the client is dropped
    /// rather than buffered without limit.
    static let maximumLineLength = 64 * 1024

    let url: URL
    private let deliver: @MainActor (AgentEvent) -> Void
    private let queue = DispatchQueue(label: "dev.thetinygoat.flow.agent-socket")
    private let onQueueKey = DispatchSpecificKey<Void>()
    private var acceptSource: DispatchSourceRead?
    private var acceptSuspended = false
    private var clients: [Int32: Client] = [:]

    private final class Client {
        let source: DispatchSourceRead
        var buffer = Data()
        init(source: DispatchSourceRead) { self.source = source }
    }

    init(url: URL = AgentEnvironment.socketURL(), deliver: @escaping @MainActor (AgentEvent) -> Void) {
        self.url = url
        self.deliver = deliver
        queue.setSpecific(key: onQueueKey, value: ())
    }

    /// A Flow that crashed or was killed left its socket behind.
    static func removeStaleSockets(in directory: URL = AgentEnvironment.socketDirectory) {
        for socket in AgentEnvironment.sockets(in: directory) where !AgentEnvironment.isRunning(socket.pid) {
            unlink(socket.url.path)
        }
    }

    /// A handler holding the last reference runs this on the queue, so it
    /// must not wait for the queue. Nothing else can reach the state by now.
    deinit {
        tearDown()
    }

    func start() throws {
        let path = url.path
        let directory = url.deletingLastPathComponent()
        // The socket exists with the default mode until the chmod below, so
        // only the owner may reach the directory it is made in.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if chmod(directory.path, 0o700) != 0 {
            logger.error("agent socket: could not restrict \(directory.path, privacy: .public): \(String(cString: strerror(errno)), privacy: .public)")
        }
        unlink(path)
        guard let fd = UnixSocket.make() else { throw POSIXError.current }
        guard let bound = UnixSocket.withAddress(path, { bind(fd, $0, $1) }) else {
            close(fd)
            throw POSIXError(.ENAMETOOLONG)
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0, UnixSocket.setNonBlocking(fd) else {
            let error = POSIXError.current
            close(fd)
            unlink(path)
            throw error
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptClients(on: fd) }
        source.setCancelHandler { close(fd) }
        onQueue { acceptSource = source }
        source.resume()
    }

    func stop() {
        onQueue { tearDown() }
    }

    private func tearDown() {
        guard let source = acceptSource else { return }
        acceptSource = nil
        source.cancel()
        // A suspended source never runs its cancel handler, and releasing one crashes.
        if acceptSuspended {
            acceptSuspended = false
            source.resume()
        }
        clients.values.forEach { $0.source.cancel() }
        clients.removeAll()
        unlink(url.path)
    }

    private func onQueue(_ work: () -> Void) {
        if DispatchQueue.getSpecific(key: onQueueKey) != nil {
            work()
        } else {
            queue.sync(execute: work)
        }
    }

    /// Errors after which `accept` keeps failing until a descriptor or some
    /// memory is freed, while the socket stays readable.
    static func backsOff(after error: Int32) -> Bool {
        [EMFILE, ENFILE, ENOBUFS, ENOMEM].contains(error)
    }

    private func acceptClients(on listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else {
                if Self.backsOff(after: errno) { pauseAccepting() }
                return
            }
            UnixSocket.prepare(fd)
            guard UnixSocket.setNonBlocking(fd) else {
                close(fd)
                continue
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            clients[fd] = Client(source: source)
            source.setEventHandler { [weak self] in self?.read(from: fd) }
            source.setCancelHandler { close(fd) }
            source.resume()
        }
    }

    private func pauseAccepting() {
        guard let source = acceptSource, !acceptSuspended else { return }
        logger.error("agent socket: out of descriptors or memory, pausing new connections")
        acceptSuspended = true
        source.suspend()
        queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            guard let self, self.acceptSuspended, let source = self.acceptSource else { return }
            self.acceptSuspended = false
            source.resume()
        }
    }

    private func read(from fd: Int32) {
        guard let client = clients[fd] else { return }
        var chunk = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(fd, &chunk, chunk.count)
        if count < 0 {
            if errno == EAGAIN || errno == EINTR { return }
            disconnect(fd)
            return
        }
        guard count > 0 else {
            handle(client.buffer)
            disconnect(fd)
            return
        }
        client.buffer.append(contentsOf: chunk[..<count])
        while let newline = client.buffer.firstIndex(of: UInt8(ascii: "\n")) {
            guard client.buffer.distance(from: client.buffer.startIndex, to: newline) <= Self.maximumLineLength else {
                rejectOversizedLine(fd)
                return
            }
            handle(client.buffer[client.buffer.startIndex..<newline])
            client.buffer.removeSubrange(client.buffer.startIndex...newline)
        }
        if client.buffer.count > Self.maximumLineLength {
            rejectOversizedLine(fd)
        }
    }

    private func rejectOversizedLine(_ fd: Int32) {
        logger.error("agent socket: dropped a client sending a line over \(Self.maximumLineLength) bytes")
        disconnect(fd)
    }

    private func disconnect(_ fd: Int32) {
        clients.removeValue(forKey: fd)?.source.cancel()
    }

    private func handle(_ line: Data) {
        guard !line.isEmpty else { return }
        do {
            let event = try AgentEvent(line: Data(line))
            DispatchQueue.main.async { [deliver] in deliver(event) }
        } catch {
            logger.error("agent socket: dropped a malformed line: \(error, privacy: .public)")
        }
    }
}

private extension POSIXError {
    static var current: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
