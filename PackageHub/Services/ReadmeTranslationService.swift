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

/// README 翻译服务：优先使用微软 Edge 翻译公开接口（国内网络通常可直连），
/// 失败时依次回退 Google 翻译和 MyMemory。
/// 翻译前保护代码块、Markdown 链接/图片和 HTML 标签，避免翻译把格式改坏。
enum ReadmeTranslationService {
    private static let tokenPrefix = "ZXQSEG"
    private static let tokenSuffix = "QXZ"
    private static let edgeEndpoint = "https://edge.microsoft.com/translate/translatetext?to=zh-Hans&isEnterpriseClient=false"
    private static let edgeUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/113.0.0.0 Safari/537.36 Edg/113.0.1774.35"

    static func translateToSimplifiedChinese(_ text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }

        let (protectedText, replacements) = protectStructure(in: trimmed)
        let chunks = chunkText(protectedText, limit: 1600)

        var translatedParts: [String] = []
        do {
            translatedParts = try await translateWithEdgeBatch(chunks)
        } catch {
            var parts: [String] = []
            for chunk in chunks {
                parts.append(try await translateChunkWithFallbacks(chunk))
            }
            translatedParts = parts
        }

        let result = restoreStructure(translatedParts.joined(separator: "\n"), replacements: replacements)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 格式保护

    /// 把代码块、图片、链接和 HTML 标签替换成不会被翻译的占位符。
    /// 嵌套结构（例如 [![徽章](图片)](链接) 或 <img src="URL">）会生成多层占位符，
    /// 还原时必须按逆序展开，避免外层先展开后内层占位符残留。
    static func protectStructure(in text: String) -> (String, [String]) {
        var current = text
        var replacements: [String] = []
        let patterns = [
            "```[\\s\\S]*?```",
            "`[^`\\n]+`",
            "\\[!\\[[^\\]]*\\]\\([^\\)]+\\)\\]\\([^\\)]+\\)",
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

    /// 把占位符换回原始 Markdown / HTML。按逆序展开可正确还原嵌套占位符。
    static func restoreStructure(_ text: String, replacements: [String]) -> String {
        var result = text
        for (index, original) in replacements.enumerated().reversed() {
            result = result.replacingOccurrences(of: "\(tokenPrefix)\(index)\(tokenSuffix)", with: original)
        }
        return result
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

    // MARK: - 翻译接口（多级回退）

    private static func translateChunkWithFallbacks(_ chunk: String) async throws -> String {
        var lastError: Error?
        do {
            let pieces = try await translateWithEdgeBatch([chunk])
            if let piece = pieces.first, !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return piece
            }
            lastError = ReadmeTranslationError.emptyResponse
        } catch {
            lastError = error
        }
        do {
            return try await translateWithGoogle(chunk)
        } catch {
            lastError = error
        }
        // MyMemory 单次限制较短，按 400 字符拆开。
        do {
            var output = ""
            for part in chunkText(chunk, limit: 400) {
                let piece = try await translateWithMyMemory(part)
                output += output.isEmpty ? piece : "\n" + piece
            }
            if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return output
            }
            lastError = ReadmeTranslationError.emptyResponse
        } catch {
            lastError = error
        }
        throw lastError ?? ReadmeTranslationError.network("翻译服务请求失败")
    }

    /// 微软 Edge 翻译公开接口，支持一次提交多个文本块，返回顺序与输入一致。
    private static func translateWithEdgeBatch(_ texts: [String]) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        guard let url = URL(string: edgeEndpoint) else {
            throw ReadmeTranslationError.network("翻译地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(edgeUserAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: texts)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw ReadmeTranslationError.network("微软翻译请求失败（HTTP \(code)）")
        }
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [Any], rows.count == texts.count else {
            throw ReadmeTranslationError.emptyResponse
        }
        var result: [String] = []
        for row in rows {
            guard let dict = row as? [String: Any],
                  let translations = dict["translations"] as? [[String: Any]],
                  let text = translations.first?["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ReadmeTranslationError.emptyResponse
            }
            result.append(text)
        }
        return result
    }

    private static func translateWithGoogle(_ text: String) async throws -> String {
        guard let url = URL(string: "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=zh-CN&dt=t") else {
            throw ReadmeTranslationError.network("翻译地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(edgeUserAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data("q=\(formEncode(text))".utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw ReadmeTranslationError.network("Google 翻译请求失败（HTTP \(code)）")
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
        request.setValue(edgeUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 429 {
                throw ReadmeTranslationError.network("备用翻译服务请求过于频繁，请稍后再试")
            }
            throw ReadmeTranslationError.network("备用翻译服务请求失败（HTTP \(code)）")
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