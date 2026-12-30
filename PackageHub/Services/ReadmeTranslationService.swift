import Foundation

enum ReadmeTranslationError: LocalizedError {
    case emptyResponse
    case network(String)

    var errorDescription: String? {
        switch self {
        case .emptyResponse:
            return "翻译服务返回了空结果"
        case .network(let message):
            return message
        }
    }
}

/// README 翻译服务：优先 Google 翻译公开接口，失败时回退 MyMemory。
/// 翻译前保护代码块、Markdown 链接/图片和 HTML 标签，避免翻译把格式改坏。
enum ReadmeTranslationService {
    private static let tokenPrefix = "ZXQSEG"
    private static let tokenSuffix = "QXZ"

    static func translateToSimplifiedChinese(_ text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }

        let (protectedText, replacements) = protectStructure(in: trimmed)
        let chunks = chunkText(protectedText, limit: 1600)
        var translatedParts: [String] = []
        for chunk in chunks {
            let piece = try await translateChunk(chunk)
            translatedParts.append(piece)
        }
        var result = translatedParts.joined(separator: "\n")
        for (index, original) in replacements.enumerated() {
            result = result.replacingOccurrences(of: "\(tokenPrefix)\(index)\(tokenSuffix)", with: original)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 格式保护

    private static func protectStructure(in text: String) -> (String, [String]) {
        var current = text
        var replacements: [String] = []
        let patterns = [
            "```[\\s\\S]*?```",
            "`[^`\\n]+`",
            "!\\[[^\\]]*\\]\\([^\\)]+\\)",
            "\\[[^\\]]+\\]\\([^\\)]+\\)",
            "https?://[^\\s)\\]>]+",
            "<[^>]+>"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = current as NSString
            let matches = regex.matches(in: current, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let original = ns.substring(with: match.range)
                let token = "\(tokenPrefix)\(replacements.count)\(tokenSuffix)"
                replacements.append(original)
                current = (current as NSString).replacingCharacters(in: match.range, with: token)
            }
        }
        return (current, replacements)
    }

    private static func chunkText(_ text: String, limit: Int) -> [String] {
        guard text.count > limit else { return [text] }
        var chunks: [String] = []
        var current = ""
        for line in text.components(separatedBy: "\n") {
            if line.count > limit {
                if !current.isEmpty { chunks.append(current); current = "" }
                var rest = line
                while rest.count > limit {
                    let idx = rest.index(rest.startIndex, offsetBy: limit)
                    chunks.append(String(rest[..<idx]))
                    rest = String(rest[idx...])
                }
                if !rest.isEmpty { current = rest }
                continue
            }
            if current.count + line.count + 1 > limit, !current.isEmpty {
                chunks.append(current)
                current = line
            } else {
                current += (current.isEmpty ? "" : "\n") + line
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    // MARK: - 翻译接口

    private static func translateChunk(_ chunk: String) async throws -> String {
        do {
            return try await translateWithGoogle(chunk)
        } catch {
            // Google 接口不可用时回退 MyMemory；它单次限制较短，按 450 字符拆开。
            var output = ""
            for part in chunkText(chunk, limit: 450) {
                let piece = try await translateWithMyMemory(part)
                output += output.isEmpty ? piece : "\n" + piece
            }
            return output
        }
    }

    private static func translateWithGoogle(_ text: String) async throws -> String {
        guard let url = URL(string: "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=zh-CN&dt=t") else {
            throw ReadmeTranslationError.network("翻译地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("q=\(formEncode(text))".utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ReadmeTranslationError.network("Google 翻译请求失败")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = json.first as? [Any] else {
            throw ReadmeTranslationError.emptyResponse
        }
        var output = ""
        for item in sentences {
            guard let row = item as? [Any], let piece = row.first as? String else { continue }
            output += piece
        }
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReadmeTranslationError.emptyResponse
        }
        return output
    }

    private static func translateWithMyMemory(_ text: String) async throws -> String {
        guard let url = URL(string: "https://api.mymemory.translated.net/get?q=\(formEncode(text))&langpair=en%7Czh-CN") else {
            throw ReadmeTranslationError.network("备用翻译地址无效")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ReadmeTranslationError.network("备用翻译服务请求失败")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responseData = json["responseData"] as? [String: Any],
              let translated = responseData["translatedText"] as? String,
              !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReadmeTranslationError.emptyResponse
        }
        return decodeHTMLEntities(translated)
    }

    private static func formEncode(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
        let map = [
            "&quot;": "\"",
            "&#39;": "'",
            "&amp;": "&",
            "&lt;": "<",
            "&gt;": ">",
            "&nbsp;": " "
        ]
        for (k, v) in map {
            result = result.replacingOccurrences(of: k, with: v)
        }
        return result
    }
}