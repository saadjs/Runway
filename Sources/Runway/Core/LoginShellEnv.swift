import Foundation

/// Env vars as the login shell sees them; apps launched by launchd don't source the user's profile.
enum LoginShellEnv {
    private static let lock = NSLock()
    private static var cache: [String: String?] = [:]

    static func values(_ names: [String]) -> [String: String] {
        let environment = ProcessInfo.processInfo.environment
        return lock.withLock {
            var result: [String: String] = [:]
            var missing: [String] = []
            for name in names {
                if let direct = environment[name]?.nonBlank {
                    result[name] = direct
                } else if let cached = cache[name] {
                    result[name] = cached
                } else {
                    missing.append(name)
                }
            }
            if !missing.isEmpty, let values = readFromLoginShell(missing) {
                for (name, value) in zip(missing, values) {
                    cache.updateValue(value, forKey: name)
                    result[name] = value
                }
            }
            return result
        }
    }

    static func resetCacheForTesting() {
        lock.lock()
        cache = [:]
        lock.unlock()
    }

    static func readFromLoginShell(_ names: [String], timeout: TimeInterval = 2) -> [String?]? {
        // Names are interpolated into the shell command.
        guard !names.isEmpty, names.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } })
        else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: loginShellPath())
        // The leading separator isolates profile output from the first value.
        let arguments = names.map { "\"${\($0)-}\"" }.joined(separator: " ")
        process.arguments = ["-lc", "printf '\\0%s' \(arguments)"]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }

        let box = OutputBox()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            box.data = stdout.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }

        guard exited.wait(timeout: .now() + timeout) != .timedOut else {
            process.terminate()
            return nil
        }
        guard drained.wait(timeout: .now() + 1) == .success, process.terminationStatus == 0,
              let output = String(data: box.data, encoding: .utf8) else { return nil }
        let parts = output.components(separatedBy: "\0").dropFirst()
        guard parts.count == names.count else { return nil }
        return parts.map(\.nonBlank)
    }

    private final class OutputBox: @unchecked Sendable {
        var data = Data()
    }

    private static func loginShellPath() -> String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"]?.nonBlank,
           FileManager.default.isExecutableFile(atPath: shell) {
            return shell
        }
        if let pw = getpwuid(getuid()), let shell = pw.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return "/bin/zsh"
    }
}

extension String {
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
