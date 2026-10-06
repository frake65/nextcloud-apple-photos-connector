import Foundation
import Darwin

enum UploadDiagnostics {
    static let enabled = ProcessInfo.processInfo.environment["APC_UPLOAD_DIAGNOSTICS"] == "1"

    static func trace(action: String, runID: String, uploadID: String, assetID: String,
                      http: Int? = nil, code: String? = nil, result: String? = nil, state: String? = nil) {
        guard enabled else { return }
        var fields = ["UPLOAD_TRACE", "action=\(action)", "run=\(short(runID))",
                      "upload=\(short(uploadID))", "asset=\(short(assetID))"]
        if let http { fields.append("http=\(http)") }
        if let code { fields.append("code=\(safe(code))") }
        if let result { fields.append("result=\(safe(result))") }
        if let state { fields.append("state=\(safe(state))") }
        print(fields.joined(separator: " "))
    }

    private static func short(_ value: String) -> String {
        String(value.prefix(8))
    }

    private static func safe(_ value: String) -> String {
        let allowed = value.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        return allowed.isEmpty ? "none" : String(allowed.prefix(32))
    }

    static func log(_ phase: String, bytes: Int64? = nil, count: Int? = nil, retry: Int? = nil, status: Int? = nil) {
        guard enabled else { return }
        var fields = ["phase=\(phase)", "rssBytes=\(rssBytes())"]
        if let bytes { fields.append("bytes=\(bytes)") }; if let count { fields.append("count=\(count)") }
        if let retry { fields.append("retry=\(retry)") }; if let status { fields.append("httpStatus=\(status)") }
        print("APC_UPLOAD_DIAGNOSTIC " + fields.joined(separator: " "))
    }
    private static func rssBytes() -> UInt64 {
        var info = mach_task_basic_info(); var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }
}
