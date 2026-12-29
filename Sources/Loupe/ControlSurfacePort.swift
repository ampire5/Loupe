import AppKit

/// A login-session-local request/reply port. The run loop executes commands on the viewer's main thread.
@MainActor final class ControlSurfacePort {
    private var port: CFMessagePort?
    private let reply: (String) -> [String: String]

    init?(name: String, reply: @escaping (String) -> [String: String]) {
        self.reply = reply
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        guard let port = CFMessagePortCreateLocal(nil, name as CFString, { _, _, data, pointer in
            guard let pointer, let data, CFDataGetLength(data) < 128,
                  let request = String(data: data as Data, encoding: .utf8) else { return nil }
            let owner = Unmanaged<ControlSurfacePort>.fromOpaque(pointer).takeUnretainedValue()
            let response: Data? = MainActor.assumeIsolated {
                try? JSONSerialization.data(withJSONObject: owner.reply(request))
            }
            return response.map { Unmanaged.passRetained($0 as CFData) }
        }, &context, nil), let source = CFMessagePortCreateRunLoopSource(nil, port, 0) else { return nil }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
}
