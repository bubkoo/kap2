import Darwin
import Dispatch

final class ControlServer: @unchecked Sendable {
    private let source: DispatchSourceRead
    private let workers = DispatchQueue(label: "com.bubkoo.kap2.agent-requests", attributes: .concurrent)
    private let capacity = DispatchSemaphore(value: 8)
    private let handler: @MainActor @Sendable (ControlRequest) async -> ControlResponse

    init(handler: @escaping @MainActor @Sendable (ControlRequest) async -> ControlResponse) throws {
        let listener = try ControlSocket.listen()
        self.handler = handler
        source = DispatchSource.makeReadSource(fileDescriptor: listener.fd,
            queue: DispatchQueue(label: "com.bubkoo.kap2.agent-listener"))
        source.setEventHandler { [weak self] in self?.acceptConnections(listener.fd) }
        source.setCancelHandler {
            close(listener.fd)
            unlink(listener.path)
            close(listener.lock)
        }
        source.activate()
    }

    deinit { source.cancel() }

    private func acceptConnections(_ listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 && errno == EINTR { continue }
            guard fd >= 0 else { return }
            guard capacity.wait(timeout: .now()) == .success else { close(fd); continue }
            workers.async { [self] in readRequest(fd) }
        }
    }

    private func readRequest(_ fd: Int32) {
        do {
            try ControlSocket.configure(fd)
            try ControlSocket.verifyPeer(fd)
        } catch {
            close(fd)
            capacity.signal()
            return
        }
        do {
            let request = try ControlSocket.receive(ControlRequest.self, from: fd)
            Task {
                let response = await handler(request)
                workers.async { [self] in finish(fd, response) }
            }
        } catch {
            finish(fd, ControlResponse(error: ControlFailure("INVALID_REQUEST", "Could not read the control request.")))
        }
    }

    private func finish(_ fd: Int32, _ response: ControlResponse) {
        defer { close(fd); capacity.signal() }
        try? ControlSocket.send(response, to: fd)
    }
}
