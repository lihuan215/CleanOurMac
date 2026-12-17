import Foundation

/// 子进程执行封装
enum Shell {
    struct Result {
        let status: Int32
        let output: String
        var ok: Bool { status == 0 }
    }

    /// 普通权限执行，不经过 shell（参数逐个传递，避免注入）
    /// - Parameter timeout: 超时秒数；超时后会先发送 SIGTERM，再兜底 SIGKILL
    static func run(_ path: String, _ args: [String], timeout: TimeInterval? = nil) async -> Result {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = args
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: Result(status: -1, output: error.localizedDescription))
                    return
                }

                let state = TimeoutState()
                var timer: DispatchSourceTimer?
                if let timeout, timeout > 0 {
                    let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                    source.schedule(deadline: .now() + timeout)
                    source.setEventHandler {
                        guard process.isRunning else { return }
                        state.markTimedOut()
                        process.terminate()
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                            if process.isRunning {
                                kill(process.processIdentifier, SIGKILL)
                            }
                        }
                    }
                    source.resume()
                    timer = source
                }

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timer?.cancel()
                var text = String(data: data, encoding: .utf8) ?? ""
                if state.timedOut {
                    let note = L("操作超时，已终止")
                    text = text.isEmpty ? note : text + "\n" + note
                }
                continuation.resume(returning: Result(status: process.terminationStatus, output: text))
            }
        }
    }

    /// 通过 shell 执行一段命令（内部自行负责转义）
    static func runShell(_ command: String, timeout: TimeInterval? = nil) async -> Result {
        await run("/bin/zsh", ["-c", command], timeout: timeout)
    }
}

/// 跨线程记录子进程是否已超时（避免数据竞争）
private final class TimeoutState {
    private let lock = NSLock()
    private var value = false

    var timedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func markTimedOut() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

/// 需要管理员权限的操作：借 osascript 弹系统授权框
enum Privileged {
    static func run(_ command: String, prompt: String = L("CleanOurMac 需要管理员权限来执行此操作。")) async -> Shell.Result {
        let script = "do shell script \"\(Quote.appleScript(command))\" with administrator privileges with prompt \"\(Quote.appleScript(prompt))\""
        let result = await Shell.run("/usr/bin/osascript", ["-e", script])
        if result.status != 0, result.output.contains("-128") {
            return Shell.Result(status: -128, output: L("已取消授权"))
        }
        return result
    }

    /// 批量删除（一次授权搞定所有系统路径）
    static func remove(paths: [String], prompt: String = L("CleanOurMac 需要管理员权限来清理系统级缓存。此操作会永久删除，无法从废纸篓恢复。")) async -> Shell.Result {
        guard !paths.isEmpty else { return Shell.Result(status: 0, output: "") }
        let joined = paths.map { Quote.shell($0) }.joined(separator: " ")
        return await run("/bin/rm -rf \(joined) 2>&1", prompt: prompt)
    }
}
