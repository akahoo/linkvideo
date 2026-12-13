import Foundation

/// A bounded support summary, excluding clipboard contents, media and credentials.
public enum SaveDiagnostics {
    public static func report(version: String, build: String, system: String, workID: String?,
                              images: Int, videos: Int, saved: Int, failed: Int, messages: [String]) -> String {
        let details = messages.suffix(16).map(redacted).filter { !$0.isEmpty }
        return (["DouCun \(redacted(version)) · build \(redacted(build))",
                 "系统：iOS \(redacted(system))",
                 "作品编号：\(workID.flatMap { !$0.isEmpty && $0.utf8.count <= 32 && $0.utf8.allSatisfy({ (48...57).contains($0) }) ? $0 : nil } ?? "未确认")",
                 "已解析：\(max(0, images)) 张图 / \(max(0, videos)) 段视频",
                 "当前作品已保存：\(max(0, saved)) 项；失败：\(max(0, failed)) 项"] + details).joined(separator: "\n")
    }

    public static func redacted(_ message: String) -> String {
        var text = String(message.prefix(8_192))
        let urlPattern = #"(?i)\b(?:https?|file)://[^\s<>"'“”]+"#
        if let regex = try? NSRegularExpression(pattern: urlPattern) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let range = Range(match.range, in: text) else { continue }
                let raw = String(text[range])
                let replacement: String
                if let parts = URLComponents(string: raw),
                   ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
                   let host = parts.host, host.utf8.count <= 253,
                   host.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil {
                    replacement = "\(host)（地址已省略）"
                } else { replacement = "[地址已省略]" }
                text.replaceSubrange(range, with: replacement)
            }
        }
        text = text.replacingOccurrences(of: #"(?:/Users/|/private/|/var/)[^\s<>"'“”]+"#,
                                         with: "[本机路径已省略]", options: .regularExpression)
        let sensitive = #"(?i)\b(?:cookie|set-cookie|authorization|proxy-authorization|access[_-]?token|refresh[_-]?token|token|signature|x-bogus|x-argus|x-gorgon|api[_-]?key|password)["']?\s*[:=]|\bbearer\s+\S+"#
        return text.components(separatedBy: .newlines).prefix(12).map { line in
            if line.range(of: sensitive, options: .regularExpression) != nil { return "[敏感字段已省略]" }
            return String(line.prefix(400))
        }.joined(separator: "\n")
    }
}
