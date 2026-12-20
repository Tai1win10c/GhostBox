import Foundation

enum Connection {
    enum Failure: Error { case rejected }

    private static let reservedIDs: Set<String> = ["admin", "root", "all", "eth0", "reality"]
    private static let idPattern = "^[a-z0-9][a-z0-9_-]{0,23}$"

    static var profile: ProfileConfig { ProfileConfig.load() }
    static var folder: URL { ProfileConfig.panelFolder }
    static var console: URL? { profile.validatedConsoleURL }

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

    static func fetch(_ device: Device? = nil) async throws -> Snapshot {
        let cfg = profile
        var command = "status"
        if let device {
            guard isValidDeviceID(device.id) else { throw Failure.rejected }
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
        return snapshot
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
