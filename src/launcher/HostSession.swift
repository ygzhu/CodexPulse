import Foundation

struct RemoteMachine: Decodable, Identifiable, Equatable {
    enum Status: String, Decodable {
        case ready, idle, busy, denied, error, changed, offline, auth, disabled, deployment
    }

    let id: String
    let alias: String
    let authorized: Bool
    let autoUpdate: Bool
    let status: Status
    let message: String?
    let removed: Bool?
    let disabled: Bool?
    let lastConnectedAt: Int?

    var isDisabled: Bool { disabled == true || status == .disabled }

    var canAuthorize: Bool {
        removed != true && !isDisabled && status != .busy
    }

    var canRead: Bool {
        authorized && removed != true && status != .denied && status != .changed
    }
}

struct HostCommand: Encodable {
    enum Action: String, Encodable {
        case machines, authorize, revoke, uninstall, autoUpdate, history
        case test, disable, enable, forget
    }

    let action: Action
    var hostId: String?
    var alias: String?
    var autoUpdate: Bool?
    var request: UUID?
    var retry: Bool?
    var days: Int?
    var thread: String?
}

/// Each launch owns one pipe. Losing the pipe can also close the client.
@MainActor
final class HostSession {
    enum State: String, Decodable {
        case started, waiting, reading, connected, unavailable, missingControls, failed, workerStopped, disconnected
    }

    private struct Event: Decodable {
        let state: State?
        let pid: pid_t?
        let thread: String?
        let hostId: String?
        let event: String?
        let machines: [RemoteMachine]?
        let request: UUID?
        let snapshot: UsageSnapshot?
        let error: String?
        let cachedAt: Int?
        let cacheError: String?
    }

    private struct HistoryRequest {
        let id: UUID
        let continuation: CheckedContinuation<UsageSnapshot, Error>
    }

    private let process = Process()
    private let input = Pipe()
    private var pendingHistory: HistoryRequest?
    private(set) var thread: String?
    private(set) var hostId: String?
    private(set) var machines: [RemoteMachine] = []
    private(set) var machineError: String?
    private(set) var clientPID: pid_t?
    private(set) var state = State.started
    private(set) var failure: String?
    private let startupTimeout: TimeInterval = 30
    private let historyTimeout: TimeInterval = 90

    func sendSettings(_ settings: ComposerSettings) throws {
        try writeLine(settings)
    }

    func send(_ command: HostCommand) throws {
        guard state != .workerStopped, state != .disconnected else {
            throw HistoryError("增强服务已断开，请重新启动并启用增强。")
        }
        try writeLine(command)
    }

    private func writeLine(_ value: some Encodable) throws {
        var line = try JSONEncoder().encode(value)
        line.append(0x0A)
        try input.fileHandleForWriting.write(contentsOf: line)
    }

    func readHistory(hostId: String, days: Int, thread: String?, retry: Bool) async throws -> UsageSnapshot {
        guard pendingHistory == nil else { throw HistoryError("上次查询尚未结束。") }
        let request = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pendingHistory = HistoryRequest(id: request, continuation: continuation)
                do {
                    try send(HostCommand(action: .history, hostId: hostId, request: request,
                                         retry: retry ? true : nil, days: days, thread: thread))
                } catch {
                    finishHistory(request, result: .failure(error))
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + historyTimeout) { [weak self] in
                    self?.finishHistory(request, result: .failure(HistoryError("远程用量查询超时，请检查连接。")))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishHistory(request, result: .failure(CancellationError()))
            }
        }
    }

    private func finishHistory(_ id: UUID, result: Result<UsageSnapshot, Error>) {
        guard let pendingHistory, pendingHistory.id == id else { return }
        self.pendingHistory = nil
        pendingHistory.continuation.resume(with: result)
    }

    private func disconnectHistory() {
        if let pendingHistory {
            finishHistory(pendingHistory.id, result: .failure(HistoryError("远程统计连接已关闭。")))
        }
    }

    private func updateState(_ state: State, from event: Event) {
        self.state = state
        thread = state == .connected ? event.thread : nil
        hostId = event.hostId
        if let pid = event.pid { clientPID = pid }
        switch state {
        case .missingControls:
            failure = "找不到模型按钮，请检查客户端版本或使用原版界面。"
        case .workerStopped:
            disconnectHistory()
            failure = "统计服务已断开，请重新启动并启用增强。"
        case .failed:
            failure = "增强服务不可用。请重新启动并启用增强，或检查客户端版本。"
        case .disconnected:
            disconnectHistory()
            failure = "客户端连接已断开。"
        default:
            failure = nil
        }
    }

    func start(settings: ComposerSettings, onChange: @escaping () -> Void,
               onAuthorization: @escaping (String) -> Void = { _ in },
               onExit: @escaping (Int32) -> Void) throws {
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.executableURL = Bundle.main.resourceURL!.appendingPathComponent("bin/pulse-core")
        process.arguments = ["bridge"]
        process.terminationHandler = { process in
            DispatchQueue.main.async {
                onExit(process.terminationStatus)
            }
        }
        // Send the first settings before launch so a write failure cannot orphan a running client.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try sendSettings(settings)
        try process.run()

        DispatchQueue.main.asyncAfter(deadline: .now() + startupTimeout) { [weak self] in
            guard let self, self.state == .started else { return }
            self.failure = "未收到界面响应，请检查 ChatGPT 版本和窗口。"
            onChange()
        }

        Task {
            let decoder = JSONDecoder()
            defer { disconnectHistory() }
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard let event = try? decoder.decode(Event.self, from: Data(line.utf8)) else {
                        failure = "无法识别连接状态，请检查安装包。"
                        disconnectHistory()
                        onChange()
                        continue
                    }
                    switch event.event {
                    case "machines":
                        guard let updated = event.machines else { continue }
                        machines = updated
                        machineError = event.error
                    case "requestAuthorization":
                        if let id = event.hostId { onAuthorization(id) }
                        continue
                    case "history":
                        guard let id = event.request else { continue }
                        if let message = event.error {
                            let problem = HistoryError(message, snapshot: event.snapshot,
                                                       cachedAt: event.cachedAt, cacheError: event.cacheError)
                            finishHistory(id, result: .failure(problem))
                        } else if var snapshot = event.snapshot {
                            snapshot.cacheError = event.cacheError
                            finishHistory(id, result: .success(snapshot))
                        } else {
                            finishHistory(id, result: .failure(HistoryError("未收到远程统计结果。")))
                        }
                        continue
                    default:
                        guard let state = event.state else { continue }
                        updateState(state, from: event)
                    }
                    onChange()
                }
            } catch {
                failure = "无法读取连接状态。"
                onChange()
            }
        }
    }
}
