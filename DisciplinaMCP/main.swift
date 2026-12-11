import AppKit

// disciplina-mcp: a Model Context Protocol server for AI assistants such as Claude.
// It speaks JSON-RPC over stdin/stdout and relays tool calls to the running Disciplina app,
// starting it in the background when needed. It never opens the database itself.
//
// Usage: Disciplina.app/Contents/MacOS/disciplina-mcp [--testing]
//   --testing  talk to a Disciplina launched for UI testing (in-memory store) instead.

setvbuf(stdout, nil, _IOLBF, 0)

let testing = CommandLine.arguments.contains("--testing")
let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

/// The app bundle this tool ships in: Disciplina.app/Contents/MacOS/disciplina-mcp.
let appURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let appInfo = Bundle(url: appURL)?.infoDictionary ?? [:]

@MainActor func log(_ message: String) { FileHandle.standardError.write(Data("disciplina-mcp: \(message)\n".utf8)) }

struct RelayError: Error { let message: String }

/// The connection to the app's automation port.
@MainActor final class AppConnection {
    private var port: CFMessagePort?
    private let name: String?

    init() {
        if let group = appInfo[Automation.appGroupKey] as? String, !group.isEmpty, !group.hasPrefix("$(") {
            name = Automation.portName(appGroup: group, testing: testing)
        } else {
            name = nil
        }
    }

    func call(_ tool: String, _ arguments: [String: Any]) throws -> [String: Any] {
        let request = try JSONSerialization.data(withJSONObject: ["tool": tool, "arguments": arguments])
        let port = try connect()
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(port, Automation.callMessage, request as CFData, 5, 30,
                                              CFRunLoopMode.defaultMode.rawValue, &reply)
        guard status == kCFMessagePortSuccess, let data = reply?.takeRetainedValue() as Data? else {
            self.port = nil
            throw RelayError(message: status == kCFMessagePortReceiveTimeout
                             ? "Disciplina did not answer within 30 seconds."
                             : "Lost the connection to Disciplina (\(status)). Try again.")
        }
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RelayError(message: "Disciplina sent an unreadable reply.")
        }
        if let error = body["error"] as? String { throw RelayError(message: error) }
        return body["result"] as? [String: Any] ?? [:]
    }

    private func connect() throws -> CFMessagePort {
        if let port, CFMessagePortIsValid(port) { return port }
        guard let name else {
            throw RelayError(message: "This copy of Disciplina is not signed with a team, so assistants cannot reach it. Build it with scripts/build-local-app.sh.")
        }
        if let port = CFMessagePortCreateRemote(nil, name as CFString) { self.port = port; return port }
        guard !testing else { throw RelayError(message: "No Disciplina test instance is running.") }
        let bundleID = appInfo["CFBundleIdentifier"] as? String ?? "com.danyloplaksyvy.Disciplina"
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        if !running { launchApp() }
        // A cold start loads the store before the port opens.
        for _ in 0..<(running ? 25 : 100) {
            Thread.sleep(forTimeInterval: 0.2)
            if let port = CFMessagePortCreateRemote(nil, name as CFString) { self.port = port; return port }
        }
        throw RelayError(message: running
            ? "Disciplina is open but not accepting assistant connections. Quit it and open this copy: \(appURL.path)"
            : "Disciplina did not start. Open it once, then try again.")
    }

    private func launchApp() {
        log("starting Disciplina in the background")
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // -g: don't activate; -j: launch hidden. The app shows no window for --background.
        open.arguments = ["-g", "-j", appURL.path, "--args", "--background"]
        try? open.run()
        open.waitUntilExit()
    }
}

let app = AppConnection()

@MainActor func toolList() -> [[String: Any]] {
    Automation.tools.map { tool in
        ["name": tool.name, "title": tool.title, "description": tool.description, "inputSchema": tool.input,
         "annotations": ["title": tool.title, "readOnlyHint": tool.readOnly, "destructiveHint": false,
                         "idempotentHint": tool.idempotent, "openWorldHint": false]]
    }
}

@MainActor func text(_ object: Any) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    return String(decoding: data, as: UTF8.self)
}

/// Answers one request. Throws `(code, message)` for JSON-RPC errors.
@MainActor func respond(_ method: String, _ params: [String: Any]) throws -> Any {
    switch method {
    case "initialize":
        let requested = params["protocolVersion"] as? String ?? ""
        return [
            "protocolVersion": supportedVersions.contains(requested) ? requested : supportedVersions[0],
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "disciplina", "title": "Disciplina",
                           "version": appInfo["CFBundleShortVersionString"] as? String ?? "0"],
            "instructions": Automation.instructions,
        ] as [String: Any]
    case "ping":
        return [String: Any]()
    case "tools/list":
        return ["tools": toolList()]
    case "tools/call":
        guard let name = params["name"] as? String, Automation.tools.contains(where: { $0.name == name }) else {
            throw RPCError(code: -32602, message: "Unknown tool: \(params["name"] ?? "")")
        }
        do {
            let result = try app.call(name, params["arguments"] as? [String: Any] ?? [:])
            return ["content": [["type": "text", "text": text(result)]], "structuredContent": result, "isError": false] as [String: Any]
        } catch let error as RelayError {
            return ["content": [["type": "text", "text": error.message]], "isError": true] as [String: Any]
        }
    default:
        throw RPCError(code: -32601, message: "Method not found: \(method)")
    }
}

struct RPCError: Error { let code: Int; let message: String }

@MainActor func send(_ message: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

while let line = readLine(strippingNewline: true) {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
    guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
        send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        continue
    }
    // Notifications (no id) and responses need no answer.
    guard let id = message["id"], let method = message["method"] as? String else { continue }
    do {
        let result = try respond(method, message["params"] as? [String: Any] ?? [:])
        send(["jsonrpc": "2.0", "id": id, "result": result])
    } catch let error as RPCError {
        send(["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]])
    } catch {
        send(["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": "\(error)"]])
    }
}
