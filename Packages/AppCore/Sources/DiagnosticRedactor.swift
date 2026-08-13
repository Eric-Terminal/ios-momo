import Foundation

public enum DiagnosticRedactor {
    public static func redact(_ text: String) -> String {
        let rules = [
            (#"(?i)\b(?:https?|socks5?|ss|vmess|vless|trojan)://[^\s]+"#, "<URL 已脱敏>"),
            (
                #"(?i)\b(password|passwd|token|secret|uuid|private-key|authorization)\s*[:=]\s*[^\s,}\]]+"#,
                "$1: <已脱敏>"
            ),
            (
                #"(?<![\d.])(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){3}(?![\d.])"#,
                "<IPv4 已脱敏>"
            ),
            (#"(?i)\b(?:[0-9a-f]{1,4}:){2,}[0-9a-f:]{0,4}\b"#, "<IPv6 已脱敏>"),
            (
                #"(?i)(?<![@\w.-])(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}(?![\w.-])"#,
                "<域名已脱敏>"
            ),
        ]
        return rules.reduce(text) { result, rule in
            result.replacingOccurrences(
                of: rule.0,
                with: rule.1,
                options: .regularExpression
            )
        }
    }
}
