import Foundation

/// Locates and supervises the local `llama-server` (llama.cpp) processes the app
/// relies on — the Qwen3-ASR server and the LFM2.5 translation server — so the
/// user no longer has to launch them in a terminal. The server is started on
/// demand when the user activates a server-backed model or turns on translation.
///
/// A server that's already answering on its port (started externally, or by us
/// earlier) is reused as-is. Only processes this manager spawned are stopped when
/// the app quits — see `ServerPidRegistry`.
actor LlamaServerManager {
    static let shared = LlamaServerManager()

    /// How to launch one server: where it should answer and the args to pass.
    struct Spec: Sendable {
        let role: String // human label, e.g. "Qwen3-ASR server"
        let baseURL: URL
        let arguments: [String] // everything after the `llama-server` binary
        var port: Int { baseURL.port ?? 0 }
    }

    /// Common `llama-server` install locations (GUI apps inherit a minimal PATH).
    private static let binaryCandidates = [
        "/opt/homebrew/bin/llama-server",
        "/usr/local/bin/llama-server",
        "/opt/homebrew/opt/llama.cpp/bin/llama-server"
    ]

    private var owned: [Int: Process] = [:] // port -> process we launched
    private var searchedBinary = false
    private var cachedBinary: String?

    /// Ensure `spec`'s server is reachable, launching it if needed and waiting
    /// until it answers. No-op if something already answers on that port.
    func ensureReachable(_ spec: Spec, status: @escaping @Sendable (String) -> Void) async throws {
        // A crashed owned child (e.g. llama-server OOM) never prunes itself from `owned`;
        // treat a dead process as absent so the next attempt relaunches immediately instead
        // of surfacing one spurious "launch failed" first.
        if let process = owned[spec.port], !process.isRunning { owned[spec.port] = nil }
        if await isReachable(spec.baseURL) { return }

        if owned[spec.port] == nil {
            guard let binary = await locateBinary() else { throw AppError.serverBinaryMissing }
            status("Starting \(spec.role)…")

            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = spec.arguments
            redirectOutput(of: process, port: spec.port)

            do {
                try process.run()
            } catch {
                throw AppError.serverLaunchFailed(spec.role)
            }

            owned[spec.port] = process
            let pid = process.processIdentifier
            ServerPidRegistry.shared.add(pid)
            process.terminationHandler = { _ in ServerPidRegistry.shared.remove(pid) }
        }

        try await waitUntilReachable(spec, status: status)
    }

    // MARK: - Private

    /// Poll until the server answers. First run downloads the GGUF, so allow a
    /// generous window; bail early if the process we own has already exited.
    private func waitUntilReachable(_ spec: Spec, status: @escaping @Sendable (String) -> Void) async throws {
        for attempt in 0 ..< 300 { // ~180s at 600ms
            if await isReachable(spec.baseURL) {
                status("\(spec.role) ready (:\(spec.port))")
                return
            }
            if let process = owned[spec.port], !process.isRunning {
                owned[spec.port] = nil
                throw AppError.serverLaunchFailed(spec.role)
            }
            if attempt == 4 {
                status("Loading \(spec.role)… (first run downloads the model)")
            }
            // Propagate cancellation: `try?` here made a cancelled caller busy-spin through the
            // remaining probes back-to-back, then throw a misleading "launch failed".
            try await Task.sleep(for: .milliseconds(600))
        }
        throw AppError.serverLaunchFailed(spec.role)
    }

    /// An OpenAI-style server answering with a non-empty model list - the same strict check as
    /// `LlamaServerClient`/`TranslationClient`. A bare 200 isn't enough: a port squatter (or a
    /// still-loading server with no model) would make `ensureReachable` succeed and never launch
    /// the real server, failing every request after.
    private func isReachable(_ baseURL: URL) async -> Bool {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/models"))
        request.timeoutInterval = 1.2
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let models = try? JSONDecoder().decode(ModelsResponse.self, from: data)
        else { return false }
        return !models.data.isEmpty
    }

    private func locateBinary() async -> String? {
        if searchedBinary { return cachedBinary }
        searchedBinary = true
        let fm = FileManager.default
        if let candidate = Self.binaryCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            cachedBinary = candidate
        } else {
            cachedBinary = await Self.loginShellWhich("llama-server")
        }
        return cachedBinary
    }

    /// GUI apps don't inherit the user's shell PATH, so ask a login shell where
    /// `llama-server` lives as a fallback to the well-known paths. Runs on a dedicated thread:
    /// `zsh -lc` sources the user's dotfiles (can take seconds), and `waitUntilExit` on this
    /// actor would block it - and a cooperative-pool thread - for the duration.
    private static func loginShellWhich(_ tool: String) async -> String? {
        let path: String? = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                process.arguments = ["-lc", "command -v \(tool)"]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else {
                    continuation.resume(returning: nil)
                    return
                }
                process.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(
                    returning: String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }
        guard let path, !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) else {
            return nil
        }
        return path
    }

    private func redirectOutput(of process: Process, port: Int) {
        let logPath = "\(NSTemporaryDirectory())mispher-llama-\(port).log"
        FileManager.default.createFile(atPath: logPath, contents: nil)
        if let handle = FileHandle(forWritingAtPath: logPath) {
            process.standardOutput = handle
            process.standardError = handle
        }
    }
}

/// The `/v1/models` response shape (only what the reachability check needs).
private struct ModelsResponse: Decodable {
    struct Model: Decodable { let id: String }
    let data: [Model]
}

/// Thread-safe registry of child server PIDs we own, so the app can SIGTERM them
/// synchronously on quit (from `applicationWillTerminate`) without awaiting the
/// actor — which might be busy polling for readiness.
final class ServerPidRegistry: @unchecked Sendable {
    static let shared = ServerPidRegistry()

    private let lock = NSLock()
    private var pids: Set<Int32> = []

    func add(_ pid: Int32) {
        lock.lock(); defer { lock.unlock() }
        pids.insert(pid)
    }

    func remove(_ pid: Int32) {
        lock.lock(); defer { lock.unlock() }
        pids.remove(pid)
    }

    func terminateAll() {
        lock.lock()
        let snapshot = pids
        pids.removeAll()
        lock.unlock()
        for pid in snapshot { kill(pid, SIGTERM) }
    }
}
