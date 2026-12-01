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

private final class ProcessBox: @unchecked Sendable {
    let process: Process
    init(_ process: Process) { self.process = process }
}

private final class OutputBox: @unchecked Sendable {
    var out = Data()
    var err = Data()
}

struct Adb: Sendable {
    let path: String

    /// Runs adb to completion and returns stdout. Cancelling the task terminates adb.
    func run(_ args: [String]) async throws -> Data {
        let process = process(args)
        let out = (process.standardOutput as! Pipe).fileHandleForReading
        let err = (process.standardError as! Pipe).fileHandleForReading
        // `waitUntilExit` can hang on a GCD thread; the termination handler cannot.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let box = ProcessBox(process)
        let result: (Data, Data) = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Blocking reads stay on GCD threads, off the Swift concurrency pool.
                DispatchQueue.global().async {
                    let output = OutputBox()
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global().async {
                        output.out = out.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global().async {
                        output.err = err.readDataToEndOfFile()
                        group.leave()
                    }
                    group.wait()
                    exited.wait()
                    continuation.resume(returning: (output.out, output.err))
                }
            }
        } onCancel: {
            box.process.terminate()
        }
        guard process.terminationStatus == 0 else {
            throw AdbError.failed(
                code: process.terminationStatus,
                stderr: String(decoding: result.1, as: UTF8.self))
        }
        return result.0
    }

    func runText(_ args: [String]) async throws -> String {
        String(decoding: try await run(args), as: UTF8.self)
    }

    /// Blocking variant for app shutdown, where async work would not get to run.
    func runBlocking(_ args: [String]) {
        let process = process(args)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else { return }
        exited.wait()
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
}
