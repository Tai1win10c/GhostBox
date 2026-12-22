import Foundation

enum Connection {
    enum Failure: Error { case rejected }

    private static let reservedIDs: Set<String> = ["admin", "root", "all", "eth0", "reality"]
    private static let idPattern = "^[a-z0-9][a-z0-9_-]{0,23}$"

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 16
        return URLSession(configuration: cfg)
    }()

    static var profile: ProfileConfig { ProfileConfig.load() }
    static var folder: URL { ProfileConfig.panelFolder }
    static var console: URL? { profile.validatedConsoleURL }
    static var dashboardURL: URL? { profile.validatedDashboardURL }

    static func isValidDeviceID(_ id: String) -> Bool {
        guard !reservedIDs.contains(id) else { return false }
        return id.range(of: idPattern, options: .regularExpression) != nil
    }

    static func perform(_ path: String, _ args: [String]) async throws -> Data {
        try await Task.detached(priority: .utility) {
            let task = Process(), output = Pipe()
            task.executableURL = URL(fileURLWithPath: path)
            task.arguments = args
            task.standardInput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            task.standardOutput = output
            try task.run()
            let deadline = Date().addingTimeInterval(21)
            while task.isRunning && Date() < deadline {
                try await Task.sleep(for: .milliseconds(60))
            }
            if task.isRunning {
                task.terminate()
                throw Failure.rejected
            }
            guard task.terminationStatus == 0 else { throw Failure.rejected }
            return output.fileHandleForReading.readDataToEndOfFile()
        }.value
    }

    private static func measureHealthRTT(baseURL: URL) async -> Int? {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/health"))
        req.timeoutInterval = 3
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let t0 = CFAbsoluteTimeGetCurrent()
        do {
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return max(1, Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()))
        } catch {
            return nil
        }
    }

    private static func fetchViaTailscale(baseURL: URL, _ device: Device?, fresh: Bool) async throws -> FetchEnvelope {
        let url: URL
        var req: URLRequest
        if let device {
            let action = device.paused ? "resume" : "pause"
            url = baseURL.appendingPathComponent("api/device/\(device.id)/\(action)")
            req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("1", forHTTPHeaderField: "X-Svp-Action")
            req.timeoutInterval = 16
        } else {
            var comps = URLComponents(url: baseURL.appendingPathComponent("api/status"), resolvingAgainstBaseURL: false)!
            if fresh { comps.queryItems = [URLQueryItem(name: "fresh", value: "1")] }
            url = comps.url!
            req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 6
        }
        req.cachePolicy = .reloadIgnoringLocalCacheData

        async let rttTask = measureHealthRTT(baseURL: baseURL)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw Failure.rejected }
        if device != nil && http.statusCode == 409 {
            // Baseline verification failed on server; do not retry over SSH
            throw Failure.rejected
        }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let env = try JSONDecoder().decode(DashboardEnvelope.self, from: data)
        let ids = env.panel.clients.map(\.id)
        guard env.ok,
              !ids.isEmpty,
              Set(ids).count == ids.count,
              ids.allSatisfy(isValidDeviceID) else { throw Failure.rejected }
        let rtt = await rttTask
        return FetchEnvelope(
            snapshot: env.panel,
            ping: env.ping,
            tailscale: env.tailscale,
            channel: .tailscale,
            rttMs: rtt
        )
    }

    private static func fetchViaSSH(_ device: Device?) async throws -> FetchEnvelope {
        let cfg = profile
        var command = "status"
        if let device {
            command = (device.paused ? "resume " : "pause ") + device.id
        }
        let data = try await perform(
            "/usr/bin/ssh",
            ["-nT", "-F", folder.appendingPathComponent("config").path, cfg.sshHost, command]
        )
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        let ids = snapshot.clients.map(\.id)
        guard !ids.isEmpty,
              Set(ids).count == ids.count,
              ids.allSatisfy(isValidDeviceID) else { throw Failure.rejected }
        return FetchEnvelope(snapshot: snapshot, ping: nil, tailscale: nil, channel: .wireguard, rttMs: nil)
    }

    static func fetchEnvelope(_ device: Device? = nil, fresh: Bool = false) async throws -> FetchEnvelope {
        if let device {
            guard isValidDeviceID(device.id) else { throw Failure.rejected }
        }
        if let baseURL = dashboardURL {
            do {
                return try await fetchViaTailscale(baseURL: baseURL, device, fresh: fresh)
            } catch Failure.rejected {
                // Explicit security/policy rejection from server or invalid device ID: do not fall back
                throw Failure.rejected
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return try await fetchViaSSH(device)
            }
        }
        return try await fetchViaSSH(device)
    }

    static func fetch(_ device: Device? = nil) async throws -> Snapshot {
        try await fetchEnvelope(device).snapshot
    }

    static func testNode() async -> Bool? {
        guard let nodeName = profile.loonNodeName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !nodeName.isEmpty,
              FileManager.default.isExecutableFile(atPath: "/usr/local/bin/loon-cli") else {
            return nil
        }
        struct Test: Decodable { let result: String }
        guard let data = try? await perform("/usr/local/bin/loon-cli", ["benchmark", "node", nodeName]),
              let response = try? JSONDecoder().decode(Test.self, from: data) else {
            return nil
        }
        return response.result == "success"
    }
}
