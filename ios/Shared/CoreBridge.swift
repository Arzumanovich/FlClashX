import FlClashCore
import Foundation

/// Swift face of the gomobile core (core/mobile): one per process, the app's
/// for parsing and offline work, the extension's for the running tunnel.
final class CoreResultHandler: NSObject, MobileResultHandlerProtocol {
    private let callback: (Data) -> Void

    init(_ callback: @escaping (Data) -> Void) {
        self.callback = callback
    }

    func onResult(_ data: Data?) throws {
        callback(data ?? Data())
    }
}

enum CoreBridge {
    /// Answers on a Go thread, possibly before it returns.
    static func invoke(_ call: String, reply: @escaping (Data) -> Void) {
        MobileInvokeMethod(call, CoreResultHandler(reply))
    }

    /// For the extension's start, which runs its steps in order.
    static func invokeSync(_ call: String, timeout: TimeInterval = 60) -> Data? {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Data?
        invoke(call) { data in
            result = data
            semaphore.signal()
        }
        return semaphore.wait(timeout: .now() + timeout) == .success ? result : nil
    }

    static func call(_ method: String, _ arguments: Any?, id: String = "native") -> String {
        var call: [String: Any] = ["id": id, "method": method]
        call["arguments"] = arguments ?? NSNull()
        return call.jsonString ?? "{}"
    }

    /// The error message a core response carries, if any.
    static func errorMessage(_ response: Data?) -> String? {
        guard let response,
              let json = try? JSONSerialization.jsonObject(with: response) as? [String: Any]
        else {
            return "no response"
        }
        if let error = json["error"] as? [String: Any] {
            return error["message"] as? String ?? "core error"
        }
        if let message = json["result"] as? String, !message.isEmpty {
            return message
        }
        return nil
    }

    static func setEventListener(_ listener: ((Data) -> Void)?) {
        MobileSetEventListener(listener.map { CoreResultHandler($0) })
    }
}
