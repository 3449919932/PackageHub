import Foundation
import zlib

enum SourceError: LocalizedError {
    case badURL
    case notFound
    case parseFailed
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "源地址无效"
        case .notFound:
            return "找不到 Packages 或 Packages.gz（404）"
        case .parseFailed:
            return "Packages 解析失败（可能是压缩格式不支持）"
        case .http(let code):
            return "服务器返回 HTTP \(code)"
        }
    }
}

enum SourceParser {
    static func parse(_ text: String) -> [SourcePackage] {
        var packages: [SourcePackage] = []
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var blockLines: [String] = []

        for rawLine in normalized.components(separatedBy: "\n") {
            if rawLine.trimmingCharacters(in: .whitespaces).isEmpty {
                if let pkg = parseBlock(blockLines) { packages.append(pkg) }
                blockLines.removeAll()
            } else {
                blockLines.append(rawLine)
            }
        }
        if let pkg = parseBlock(blockLines) { packages.append(pkg) }
        return packages
    }

    private static func parseBlock(_ lines: [String]) -> SourcePackage? {
        guard !lines.isEmpty else { return nil }
        var fields: [String: String] = [:]
        var currentKey: String?

        for line in lines {
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                if let key = currentKey {
                    let part = line.trimmingCharacters(in: .whitespaces)
                    let old = fields[key] ?? ""
                    fields[key] = old.isEmpty ? part : old + "\n" + part
                }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                fields[key] = value
                currentKey = key
            }
        }

        guard let name = fields["package"], let version = fields["version"] else { return nil }
        return SourcePackage(
            name: name,
            version: version,
            architecture: fields["architecture"] ?? "iphoneos-arm64",
            filename: fields["filename"] ?? "",
            sha256: fields["sha256"],
            description: fields["description"],
            section: fields["section"],
            fields: fields
        )
    }
}

/// 支持 gzip 容器（Packages.gz）。用 zlib 的 inflateInit2(windowBits = 15 + 16) 自动识别 gzip 头。
func gunzip(_ input: Data) -> Data? {
    guard !input.isEmpty else { return nil }
    var stream = z_stream()
    let initStatus = inflateInit2_(&stream, 15 + 16, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
    guard initStatus == Z_OK else { return nil }
    defer { inflateEnd(&stream) }

    var output = Data()
    let chunkSize = 64 * 1024
    var chunk = [UInt8](repeating: 0, count: chunkSize)

    let ok: Bool = input.withUnsafeBytes { raw -> Bool in
        guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
        stream.next_in = UnsafeMutablePointer(mutating: base)
        stream.avail_in = UInt32(input.count)

        while true {
            var rc: Int32 = Z_OK
            chunk.withUnsafeMutableBufferPointer { buf in
                stream.next_out = buf.baseAddress
                stream.avail_out = UInt32(chunkSize)
                rc = inflate(&stream, Z_NO_FLUSH)
            }
            let produced = chunkSize - Int(stream.avail_out)
            if produced > 0 {
                output.append(contentsOf: chunk[0..<produced])
            }
            if rc == Z_STREAM_END { return true }
            if rc != Z_OK && rc != Z_BUF_ERROR { return false }
            if rc == Z_BUF_ERROR && produced == 0 { return false }
        }
    }
    return ok ? output : nil
}
