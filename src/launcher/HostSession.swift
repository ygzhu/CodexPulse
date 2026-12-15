import Foundation

/// Each launch owns one pipe. Losing the pipe can also close the client.
@MainActor
final class HostSession {
    enum State: String, Decodable {
        case started, waiting, reading, connected, unavailable, missingControls, failed, disconnected
    }

    private struct Event: Decodable {
        let state: State
        let pid: pid_t?
        let thread: String?
    }

    private let process = Process()
    private let input = Pipe()
    private(set) var thread: String?
    private(set) var clientPID: pid_t?
    private(set) var state = State.started
    private(set) var failure: String?
    private let startupTimeout: TimeInterval = 30

    func sendSettings(_ settings: ComposerSettings) throws {
        var line = try JSONEncoder().encode(settings)
        line.append(0x0A)
        try input.fileHandleForWriting.write(contentsOf: line)
    }

    func start(settings: ComposerSettings, onChange: @escaping () -> Void, onExit: @escaping (Int32) -> Void) throws {
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.executableURL = URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/node")
        process.arguments = [Bundle.main.resourceURL!.appendingPathComponent("host/start.mjs").path]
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
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard let event = try? decoder.decode(Event.self, from: Data(line.utf8)) else {
                        failure = "无法识别连接状态，请检查安装包。"
                        onChange()
                        continue
                    }
                    state = event.state
                    thread = state == .connected ? event.thread : nil
                    if let pid = event.pid { clientPID = pid }
                    switch state {
                    case .missingControls:
                        failure = "找不到模型按钮，请检查客户端版本或使用原版界面。"
                    case .failed:
                        failure = "增强服务不可用。请重新启动并启用增强，或检查客户端版本。"
                    case .disconnected:
                        failure = "客户端连接已断开。"
                    default:
                        failure = nil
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
