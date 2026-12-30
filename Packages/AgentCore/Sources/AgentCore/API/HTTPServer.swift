import Foundation
import Network

/// 很小的 HTTP 服务，只为上面那几个地址服务。每个连接处理一个请求就关闭。
public final class HTTPServer: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case running(port: Int)
        case failed(String)
    }

    private static let maxConnections = 32
    private static let requestTimeout: TimeInterval = 15

    private let router: APIRouter
    private let queue = DispatchQueue(label: "bubbleshell.http")
    /// 以下都只在 queue 上访问。
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var allowsLAN = false
    private var observer: (@Sendable (State) -> Void)?

    public init(router: APIRouter) { self.router = router }

    public func setObserver(_ observer: (@Sendable (State) -> Void)?) {
        queue.async { self.observer = observer }
    }

    public func start(port: Int, allowsLAN: Bool) {
        queue.async { self.startOnQueue(port: port, allowsLAN: allowsLAN) }
    }

    public func stop() {
        queue.async {
            self.stopOnQueue()
            self.observer?(.stopped)
        }
    }

    private func startOnQueue(port: Int, allowsLAN: Bool) {
        stopOnQueue()
        guard let rawPort = UInt16(exactly: port), rawPort > 0, let endpointPort = NWEndpoint.Port(rawValue: rawPort) else {
            observer?(.failed("端口要在 1 到 65535 之间"))
            return
        }
        self.allowsLAN = allowsLAN
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        do {
            let created: NWListener
            if allowsLAN {
                created = try NWListener(using: parameters, on: endpointPort)
            } else {
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
                created = try NWListener(using: parameters)
            }
            created.stateUpdateHandler = { [weak self, weak created] state in
                guard let self, let created, self.listener === created else { return }
                switch state {
                case .ready: self.observer?(.running(port: port))
                case .failed(let error):
                    self.stopOnQueue()
                    self.observer?(.failed(Self.describe(error, port: port)))
                case .waiting(let error): self.observer?(.failed(Self.describe(error, port: port)))
                default: break
                }
            }
            created.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener = created
            observer?(.starting)
            created.start(queue: queue)
        } catch {
            observer?(.failed(error.localizedDescription))
        }
    }

    private func stopOnQueue() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections = [:]
    }

    private static func describe(_ error: NWError, port: Int) -> String {
        if case .posix(.EADDRINUSE) = error { return "端口 \(port) 已被别的程序占用，请换一个" }
        return error.localizedDescription
    }

    // MARK: 连接

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maxConnections, let remote = Self.remoteAddress(of: connection) else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)

        let allowed = LANPolicy.isAllowed(remote.bytes, allowsLAN: allowsLAN, interfaces: NetworkInterfaces.current())
        guard allowed else {
            send(.json(403, APIRouter.ErrorBody(error: "只接受局域网里的请求")), on: connection)
            return
        }
        // 半天发不完一个请求的连接直接断开。等待发送结果的时间不算在内。
        let timeout = DispatchWorkItem { [weak connection] in connection?.cancel() }
        queue.asyncAfter(deadline: .now() + Self.requestTimeout, execute: timeout)
        receive(on: connection, parser: HTTPRequestParser(), remote: remote.text, timeout: timeout)
    }

    private func receive(on connection: NWConnection, parser: HTTPRequestParser, remote: String, timeout: DispatchWorkItem) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var parser = parser
            guard error == nil, let data, !data.isEmpty else {
                timeout.cancel()
                connection.cancel()
                return
            }
            switch parser.consume(data) {
            case .needsMore(let sendContinue):
                guard !isComplete else {
                    timeout.cancel()
                    connection.cancel()
                    return
                }
                if sendContinue {
                    connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                }
                self.receive(on: connection, parser: parser, remote: remote, timeout: timeout)
            case .failure(let status, let message):
                timeout.cancel()
                self.send(.json(status, APIRouter.ErrorBody(error: message)), on: connection)
            case .request(let request):
                timeout.cancel()
                let router = self.router
                Task {
                    let response = await router.respond(to: request, remote: remote)
                    self.queue.async { self.send(response, on: connection) }
                }
            }
        }
    }

    private func send(_ response: HTTPResponse, on connection: NWConnection) {
        connection.send(
            content: response.serialized(), contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() }
        )
    }

    private static func remoteAddress(of connection: NWConnection) -> (bytes: [UInt8], text: String)? {
        guard case .hostPort(let host, _) = connection.endpoint else { return nil }
        switch host {
        case .ipv4(let address): return ([UInt8](address.rawValue), "\(address)")
        case .ipv6(let address): return ([UInt8](address.rawValue), "\(address)")
        default: return nil
        }
    }
}
