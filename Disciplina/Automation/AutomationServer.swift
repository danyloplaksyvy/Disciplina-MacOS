import Foundation
import os

/// Receives tool calls from the bundled `disciplina-mcp` server on a local Mach port and runs
/// them on the main thread. Only processes on this Mac can reach the port. The name starts with
/// the app group, the only prefix the sandbox lets the app register.
@MainActor
final class AutomationServer {
    private static let log = Logger(subsystem: "com.danyloplaksyvy.Disciplina", category: "Automation")
    private let tools: AutomationTools
    private var port: CFMessagePort?

    init(tools: AutomationTools) { self.tools = tools }

    /// Starts listening. Returns false when there is no app group (an unsigned build) or another
    /// copy of Disciplina already owns the port.
    @discardableResult func start(testing: Bool) -> Bool {
        guard port == nil else { return true }
        guard let group = Bundle.main.object(forInfoDictionaryKey: Automation.appGroupKey) as? String,
              !group.isEmpty, !group.hasPrefix("$(") else {
            Self.log.notice("No app group in Info.plist; AI assistant access is off")
            return false
        }
        let name = Automation.portName(appGroup: group, testing: testing)
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        var shouldFree: DarwinBoolean = false
        guard let port = CFMessagePortCreateLocal(nil, name as CFString, { _, _, data, info in
            guard let info else { return nil }
            let request = (data as Data?) ?? Data()
            // The port's run loop source is on the main run loop.
            let response = MainActor.assumeIsolated {
                Unmanaged<AutomationServer>.fromOpaque(info).takeUnretainedValue().handle(request)
            }
            return Unmanaged.passRetained(response as CFData)
        }, &context, &shouldFree) else {
            Self.log.error("Could not register \(name, privacy: .public); AI assistant access is off")
            return false
        }
        let source = CFMessagePortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.port = port
        Self.log.info("Listening on \(name, privacy: .public)")
        return true
    }

    func stop() {
        if let port { CFMessagePortInvalidate(port) }
        port = nil
    }

    /// `{"tool": name, "arguments": {...}}` → `{"result": {...}}` or `{"error": message}`.
    func handle(_ request: Data) -> Data {
        let reply: [String: Any]
        do {
            guard let body = try JSONSerialization.jsonObject(with: request) as? [String: Any],
                  let name = body["tool"] as? String else { throw AutomationError("Malformed request.") }
            let arguments = body["arguments"] as? [String: Any] ?? [:]
            reply = ["result": try tools.call(name, arguments)]
        } catch let error as AutomationError {
            reply = ["error": error.message]
        } catch {
            reply = ["error": "Malformed request."]
        }
        return (try? JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])) ?? Data(#"{"error":"Disciplina could not encode the result."}"#.utf8)
    }
}
