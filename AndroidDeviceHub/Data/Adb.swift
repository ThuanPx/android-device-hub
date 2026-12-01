import Foundation

enum AdbError: LocalizedError {
    case failed(code: Int32, stderr: String)

    var errorDescription: String? {
        switch self {
        case .failed(let code, let stderr):
            "adb exited with \(code): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }
}

struct Adb: Sendable {
    let path: String

    /// Runs adb to completion and returns stdout.
    func run(_ args: [String]) async throws -> Data {
        let process = process(args)
        let out = process.standardOutput as! Pipe
        let err = process.standardError as! Pipe
        async let stdout = Self.readAll(out.fileHandleForReading)
        async let stderr = Self.readAll(err.fileHandleForReading)
        try process.run()
        let (outData, errData) = await (stdout, stderr)
        await Self.waitUntilExit(process)
        guard process.terminationStatus == 0 else {
            throw AdbError.failed(
                code: process.terminationStatus,
                stderr: String(decoding: errData, as: UTF8.self))
        }
        return outData
    }

    func runText(_ args: [String]) async throws -> String {
        String(decoding: try await run(args), as: UTF8.self)
    }

    /// Unstarted process with stdout/stderr pipes attached, for streaming.
    func process(_ args: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        return process
    }

    private static func readAll(_ handle: FileHandle) async -> Data {
        await Task.detached { handle.readDataToEndOfFile() }.value
    }

    private static func waitUntilExit(_ process: Process) async {
        await Task.detached { process.waitUntilExit() }.value
    }
}
