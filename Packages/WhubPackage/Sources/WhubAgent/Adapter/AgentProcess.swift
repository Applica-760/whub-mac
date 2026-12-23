import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@MainActor
final class AgentProcess {
    enum Framing {
        case line, contentLength
    }

    struct Command {
        let name: String
        let executableName: String
        let executable: String?
        let arguments: [String]
    }

    struct LineBuffer {
        private var buffer = Data()
        private var searchStart = 0

        mutating func append(_ chunk: Data, receive: (Data) throws -> Void) rethrows {
            buffer.append(chunk)
            while let newline = buffer[searchStart...].firstIndex(of: 10) {
                if newline > buffer.startIndex { try receive(Data(buffer[..<newline])) }
                buffer.removeSubrange(...newline)
                searchStart = buffer.startIndex
            }
            searchStart = buffer.endIndex
        }
    }

    struct ContentLengthBuffer {
        private static let separator = Data([13, 10, 13, 10])
        private var buffer = Data()
        private var bodyLength: Int?

        mutating func append(_ chunk: Data, receive: (Data) throws -> Void) throws {
            buffer.append(chunk)
            while true {
                if bodyLength == nil {
                    guard let end = buffer.range(of: Self.separator) else { return }
                    let header = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                    guard let line = header.components(separatedBy: "\r\n")
                        .first(where: { $0.lowercased().hasPrefix("content-length:") }),
                        let length = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)),
                        length > 0 else {
                        throw AgentError(.adapterFailed, "JSON-RPC応答のContent-Lengthが不正です。")
                    }
                    bodyLength = length
                    buffer.removeSubrange(..<end.upperBound)
                }
                guard let length = bodyLength, buffer.count >= length else { return }
                try receive(Data(buffer.prefix(length)))
                buffer.removeFirst(length)
                bodyLength = nil
            }
        }
    }

    static let defaultTerminationGracePeriod: Duration = .seconds(5)

    var onLine: ((Data) throws -> Void)?
    var onExit: ((String) -> Void)?
    private let command: Command
    private let framing: Framing
    private let terminationGracePeriod: Duration
    private var process: Process?
    private var processGroupID: pid_t?
    private var input: FileHandle?
    private var readers: [Task<Void, Never>] = []
    private var generation = UUID()
    private var diagnostics = ""
    var isRunning: Bool { process?.isRunning == true }
    var directory: URL? { process?.currentDirectoryURL }

    init(
        _ command: Command,
        framing: Framing = .line,
        terminationGracePeriod: Duration = defaultTerminationGracePeriod
    ) {
        self.command = command
        self.framing = framing
        self.terminationGracePeriod = terminationGracePeriod
    }

    func start(directory: URL, arguments: [String] = []) async throws {
        let connection = generation
        let (executable, path): (String, String)
        if let configured = command.executable {
            guard configured.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: configured) else {
                throw AgentError(.adapterFailed, "\(command.name)の実行ファイルには実行可能な絶対パスを指定してください。")
            }
            (executable, path) = (configured, ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")
        } else {
            (executable, path) = try await Self.resolveExecutable(command, directory: directory)
        }
        guard generation == connection else { throw CancellationError() }
        let child = Process()
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        child.executableURL = URL(fileURLWithPath: executable)
        child.currentDirectoryURL = directory
        child.arguments = command.arguments + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = path
        child.environment = environment
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = stderr
        try child.run()
        process = child
        processGroupID = Self.isolatedProcessGroupID(for: child.processIdentifier)
        input = stdin.fileHandleForWriting
        readers = [
            Task { [weak self] in
                do {
                    var lines = LineBuffer()
                    var frames = ContentLengthBuffer()
                    for await chunk in Self.chunks(stdout.fileHandleForReading) {
                        guard let self, self.generation == connection else { return }
                        switch framing {
                        case .line: try lines.append(chunk) { try self.onLine?($0) }
                        case .contentLength: try frames.append(chunk) { try self.onLine?($0) }
                        }
                    }
                    self?.ended(connection)
                } catch {
                    self?.ended(connection, reason: error.localizedDescription)
                }
            },
            Task { [weak self] in
                for await chunk in Self.chunks(stderr.fileHandleForReading) {
                    guard let self, self.generation == connection else { return }
                    self.diagnostics = String((self.diagnostics + String(decoding: chunk, as: UTF8.self)).suffix(4000))
                }
            }
        ]
    }

    static func resolveExecutable(_ command: Command, directory: URL) async throws -> (executable: String, path: String) {
        let shell = Process()
        let output = Pipe()
        let script = "printf '\\000%s\\000%s\\000' \"$(command -v \(command.executableName))\" \"$PATH\""
        #if os(macOS)
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lic", script]
        #else
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script]
        #endif
        shell.currentDirectoryURL = directory
        shell.standardInput = FileHandle.nullDevice
        shell.standardOutput = output
        shell.standardError = FileHandle.nullDevice
        let stream = chunks(output.fileHandleForReading)
        try shell.run()
        let reader = Task {
            var data = Data()
            for await chunk in stream { data.append(chunk) }
            return data
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            reader.cancel()
        }
        defer {
            timeout.cancel()
            if shell.isRunning { shell.terminate() }
            try? output.fileHandleForReading.close()
        }
        let data = await reader.value
        let fields = String(decoding: data, as: UTF8.self).components(separatedBy: "\0")
        guard fields.count >= 4 else {
            throw AgentError(.adapterFailed, "シェルから\(command.name)の実行パスを取得できませんでした。ターミナルの起動設定を確認してください。")
        }
        let executable = fields[fields.count - 3]
        guard executable.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: executable) else {
            throw AgentError(.adapterFailed,
                             "\(command.name) CLIが見つかりません。新しいターミナルでcommand -v \(command.executableName)を確認してください。")
        }
        return (executable, fields[fields.count - 2])
    }

    nonisolated private static func chunks(_ handle: FileHandle) -> AsyncStream<Data> {
        AsyncStream { continuation in
            handle.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    continuation.finish()
                } else {
                    continuation.yield(data)
                }
            }
            continuation.onTermination = { _ in handle.readabilityHandler = nil }
        }
    }

    func write(_ message: [String: Any]) throws {
        guard let input else { throw AgentError(.adapterFailed, "\(command.name)接続が閉じています。") }
        var data = try JSONSerialization.data(withJSONObject: message, options: [.sortedKeys])
        switch framing {
        case .line: data.append(10)
        case .contentLength:
            data.insert(contentsOf: "Content-Length: \(data.count)\r\n\r\n".utf8, at: data.startIndex)
        }
        try input.write(contentsOf: data)
    }

    private func ended(_ connection: UUID, reason: String? = nil) {
        guard generation == connection else { return }
        let message = reason ?? "\(command.name)との接続が終了しました。" + (diagnostics.isEmpty ? "" : "\n" + diagnostics)
        stop()
        onExit?(message)
    }

    func stop() {
        generation = UUID()
        readers.forEach { $0.cancel() }
        readers.removeAll()
        try? input?.close()
        input = nil
        let targetProcess = process
        let targetPGID = processGroupID
        process = nil
        processGroupID = nil
        diagnostics = ""
        if let targetPGID {
            Self.terminateProcessGroup(targetPGID, process: targetProcess, gracePeriod: terminationGracePeriod)
        } else if targetProcess?.isRunning == true {
            targetProcess?.terminate()
        }
    }

    private static func terminateProcessGroup(_ pgid: pid_t, process: Process?, gracePeriod: Duration) {
        _ = kill(-pgid, SIGTERM)
        guard isProcessGroupAlive(pgid) else { return }
        Task { @MainActor in
            let deadline = ContinuousClock.now + gracePeriod
            while isProcessGroupAlive(pgid) {
                let remaining = ContinuousClock.now.duration(to: deadline)
                if remaining <= .zero {
                    _ = kill(-pgid, SIGKILL)
                    break
                }
                try? await Task.sleep(for: min(remaining, .milliseconds(50)))
            }
            _ = process
        }
    }

    private static func isolatedProcessGroupID(for pid: pid_t) -> pid_t? {
        let pgid = getpgid(pid)
        return (pgid == pid && pgid != getpgrp()) ? pgid : nil
    }

    private static func isProcessGroupAlive(_ pgid: pid_t) -> Bool {
        if kill(-pgid, 0) == 0 { return true }
        return errno != ESRCH
    }
}
