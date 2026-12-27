import Foundation
import zlib
import CryptoKit

enum SourceError: LocalizedError {
    case badURL
    case insecure
    case tooLarge
    case notFound
    case parseFailed
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "源地址无效"
        case .insecure:
            return "仅支持 HTTPS 软件源地址（明文 HTTP 会被拒绝）"
        case .tooLarge:
            return "源索引数据过大，已中止加载"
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
    /// 单个源索引最多解析的包数量，防止恶意/异常索引耗尽内存与 UI。
    static let maxPackages = 10_000

    static func parse(_ text: String, maxPackages: Int = SourceParser.maxPackages) -> [SourcePackage] {
        var packages: [SourcePackage] = []
        let limit = max(1, maxPackages)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var blockLines: [String] = []

        for rawLine in normalized.components(separatedBy: "\n") {
            if packages.count >= limit { break }
            if rawLine.trimmingCharacters(in: .whitespaces).isEmpty {
                if packages.count < limit, let pkg = parseBlock(blockLines) { packages.append(pkg) }
                blockLines.removeAll()
            } else {
                blockLines.append(rawLine)
            }
        }
        if packages.count < limit, let pkg = parseBlock(blockLines) { packages.append(pkg) }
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
/// 解压输出有硬上限（默认 16 MB），超过立即中止，避免压缩炸弹耗尽内存。
func gunzip(_ input: Data, maxOutputBytes: Int = SourceService.maxIndexTextBytes) -> Data? {
    guard !input.isEmpty, input.count <= Int(UInt32.max), maxOutputBytes > 0 else { return nil }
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
                if output.count > maxOutputBytes - produced { return false }
                output.append(contentsOf: chunk[0..<produced])
            }
            if rc == Z_STREAM_END { return true }
            if rc != Z_OK && rc != Z_BUF_ERROR { return false }
            if rc == Z_BUF_ERROR && produced == 0 { return false }
        }
    }
    return ok ? output : nil
}

// MARK: - 一键建源：生成 GitHub Pages 越狱源所需文件

enum SourceRepoContent {
    static let workflowPath = ".github/workflows/build-repo.yml"
    static let defaultAccentHex = "#34E092"

    static func pagesBaseURL(owner: String, repo: String) -> String {
        let o = owner.lowercased()
        let r = repo.lowercased()
        if r == "\(o).github.io" {
            return "https://\(o).github.io/"
        }
        return "https://\(o).github.io/\(repo)/"
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func md5Hex(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// gzip 压缩（windowBits = 15 + 16 输出 gzip 容器）
    static func gzip(_ input: Data) -> Data? {
        guard input.count <= Int(UInt32.max) else { return nil }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_BEST_COMPRESSION,
            Z_DEFLATED,
            15 + 16,
            8,
            Z_DEFAULT_STRATEGY,
            zlibVersion(),
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = input.withUnsafeBytes { raw -> Bool in
            if let base = raw.bindMemory(to: UInt8.self).baseAddress {
                stream.next_in = UnsafeMutablePointer(mutating: base)
            }
            stream.avail_in = UInt32(input.count)

            while true {
                var rc: Int32 = Z_OK
                chunk.withUnsafeMutableBufferPointer { buf in
                    stream.next_out = buf.baseAddress
                    stream.avail_out = UInt32(chunkSize)
                    rc = deflate(&stream, Z_FINISH)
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
        return ok && !output.isEmpty ? output : nil
    }

    static func makeSourceJSON(name: String, description: String, accentHex: String) -> Data {
        let obj: [String: Any] = [
            "template": "packagehub-glass-v1",
            "name": name,
            "description": description,
            "accent": accentHex
        ]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    }

    static func makeRelease(name: String, description: String, url: String, packages: Data, packagesGz: Data) -> Data {
        let lines = [
            "Origin: \(name)",
            "Label: \(name)",
            "Suite: stable",
            "Version: 1.0",
            "Codename: ios",
            "Architectures: iphoneos-arm64 iphoneos-arm64e",
            "Components: main",
            "Description: \(description)",
            "Support: \(url)",
            "Icon: \(url)CydiaIcon.png",
            "MD5Sum:",
            " \(md5Hex(packages))  \(packages.count) Packages",
            " \(md5Hex(packagesGz))  \(packagesGz.count) Packages.gz",
            "SHA256:",
            " \(sha256Hex(packages))  \(packages.count) Packages",
            " \(sha256Hex(packagesGz))  \(packagesGz.count) Packages.gz"
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    static func makeFeaturedJSON(name: String, url: String) -> Data {
        let obj: [String: Any] = [
            "class": "FeaturedBannersView",
            "itemSize": "{400, 255}",
            "itemCornerRadius": 18,
            "banners": [
                [
                    "url": "\(url)banner.jpg",
                    "title": name,
                    "hideShadow": true,
                    "displayText": false
                ]
            ]
        ]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    }

    static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func makeIndexHTML(name: String, description: String, url: String, accentHex: String) -> Data {
        let safeName = htmlEscape(name)
        let safeDesc = htmlEscape(description)
        let safeURL = htmlEscape(url)
        let accent = accentHex.hasPrefix("#") ? accentHex : "#\(accentHex)"
        let html = """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(safeName)</title>
        <style>
        :root{color-scheme:dark;--accent:\(accent)}
        *{box-sizing:border-box}
        html,body{margin:0;min-height:100%;background:#040706;color:#f4f8f5;font-family:-apple-system,BlinkMacSystemFont,"SF Pro Display","PingFang SC",sans-serif}
        body{min-height:100vh;display:flex;align-items:center;justify-content:center;padding:28px 18px;position:relative;overflow-x:hidden}
        .bg{position:fixed;inset:0;background:#040706 url("banner.jpg") center/cover no-repeat;opacity:.55}
        .bg:after{content:"";position:absolute;inset:0;background:radial-gradient(circle at 18% 12%,color-mix(in srgb,var(--accent) 34%,transparent),transparent 46%),linear-gradient(180deg,rgba(3,6,5,.22),#040706 94%)}
        .card{position:relative;width:min(560px,100%);padding:30px 26px 26px;border-radius:30px;background:linear-gradient(145deg,rgba(255,255,255,.16),rgba(255,255,255,.05) 48%,rgba(0,0,0,.25));border:1px solid rgba(255,255,255,.20);box-shadow:0 30px 90px rgba(0,0,0,.60),inset 0 1px 0 rgba(255,255,255,.30);backdrop-filter:blur(26px) saturate(1.25);-webkit-backdrop-filter:blur(26px) saturate(1.25)}
        .head{display:flex;align-items:center;gap:16px}
        .icon{width:84px;height:84px;border-radius:23px;object-fit:cover;border:1px solid rgba(255,255,255,.28);box-shadow:0 14px 32px rgba(0,0,0,.45)}
        h1{margin:0;font-size:27px;letter-spacing:.2px;line-height:1.2}
        .desc{margin:7px 0 0;color:rgba(244,248,245,.72);font-size:14px;line-height:1.55}
        .tags{display:flex;flex-wrap:wrap;gap:8px;margin:22px 0 4px}
        .tag{padding:7px 12px;border-radius:999px;background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.13);font-size:12px;color:rgba(244,248,245,.86)}
        .btns{display:grid;gap:10px;margin-top:22px}
        .btn{display:flex;align-items:center;justify-content:center;gap:8px;padding:15px 18px;border-radius:16px;text-decoration:none;font-weight:700;font-size:15px;color:#03150d;background:linear-gradient(135deg,color-mix(in srgb,var(--accent) 88%,white),var(--accent));border:1px solid rgba(255,255,255,.36);box-shadow:inset 0 1px 0 rgba(255,255,255,.45)}
        .btn.ghost{color:#f4f8f5;background:rgba(255,255,255,.075);border:1px solid rgba(255,255,255,.16);box-shadow:none}
        .url{margin-top:20px;padding:13px 15px;border-radius:14px;background:rgba(0,0,0,.26);border:1px solid rgba(255,255,255,.09);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px;color:color-mix(in srgb,var(--accent) 70%,white);word-break:break-all;text-align:center}
        .foot{margin-top:16px;text-align:center;font-size:11px;color:rgba(244,248,245,.42)}
        @media(min-width:560px){.btns{grid-template-columns:1fr 1fr}.card{padding:34px 32px 28px}}
        </style>
        </head>
        <body>
        <div class="bg"></div>
        <main class="card">
          <div class="head">
            <img class="icon" src="CydiaIcon.png" alt="icon">
            <div>
              <h1>\(safeName)</h1>
              <p class="desc">\(safeDesc)</p>
            </div>
          </div>
          <div class="tags">
            <span class="tag">Rootless</span>
            <span class="tag">RootHide</span>
            <span class="tag">Sileo · Zebra</span>
          </div>
          <div class="btns">
            <a class="btn" href="sileo://source/\(safeURL)">在 Sileo 中打开</a>
            <a class="btn ghost" href="zbra://sources/add/\(safeURL)">在 Zebra 中打开</a>
          </div>
          <div class="url">\(safeURL)</div>
          <div class="foot">由 PackageHub 一键建源生成</div>
        </main>
        </body>
        </html>
        """
        return Data(html.utf8)
    }

    static func makeWorkflowYML() -> Data {
        let yml = #"""
name: Build Jailbreak Repo

on:
  push:
    paths: ['debs/**', 'source.json', 'scripts/**']
  workflow_dispatch:

concurrency:
  group: build-repo
  cancel-in-progress: true

permissions:
  contents: write

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Install tools
        run: sudo apt-get update && sudo apt-get install -y apt-utils dpkg-dev

      - name: Build index
        run: python3 scripts/build_source.py

      - name: Commit and push
        run: |
          git config user.name "github-actions[bot]"
          git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
          git add Packages Packages.gz Release
          if git diff --cached --quiet; then
            echo "no index changes"
          else
            git commit -m "chore: rebuild source index"
            git push origin HEAD:${GITHUB_REF_NAME}
          fi
"""#
        return Data(yml.utf8)
    }

    static func makeBuildScript() -> Data {
        let py = #"""
#!/usr/bin/env python3
import os, json, re, gzip, hashlib, subprocess

cfg = json.load(open('source.json', encoding='utf-8'))
repo_full = os.environ.get('GITHUB_REPOSITORY', '')
if '/' in repo_full:
    owner, repo = repo_full.split('/', 1)
else:
    owner, repo = '', ''

if repo.lower() == (owner.lower() + '.github.io') and owner:
    base = f"https://{owner.lower()}.github.io/"
elif owner and repo:
    base = f"https://{owner.lower()}.github.io/{repo}/"
else:
    base = cfg.get('url', '')

os.makedirs('debs', exist_ok=True)
debs = sorted(f for f in os.listdir('debs') if f.lower().endswith('.deb'))

if debs:
    out = subprocess.check_output(['apt-ftparchive', 'packages', 'debs'], text=True)
    out = re.sub(r'^Filename: (.+)$', lambda m: 'Filename: debs/' + os.path.basename(m.group(1).strip()), out, flags=re.M)
else:
    out = ''

pdata = out.encode('utf-8')
open('Packages', 'wb').write(pdata)
gz = gzip.compress(pdata, compresslevel=9, mtime=0)
open('Packages.gz', 'wb').write(gz)

name = (cfg.get('name') or repo or 'My Repo').strip()
desc = (cfg.get('description') or name).strip()

lines = [
    f"Origin: {name}",
    f"Label: {name}",
    "Suite: stable",
    "Version: 1.0",
    "Codename: ios",
    "Architectures: iphoneos-arm64 iphoneos-arm64e",
    "Components: main",
    f"Description: {desc}",
    f"Support: {base}",
    f"Icon: {base}CydiaIcon.png",
    "MD5Sum:",
    f" {hashlib.md5(pdata).hexdigest()}  {len(pdata)} Packages",
    f" {hashlib.md5(gz).hexdigest()}  {len(gz)} Packages.gz",
    "SHA256:",
    f" {hashlib.sha256(pdata).hexdigest()}  {len(pdata)} Packages",
    f" {hashlib.sha256(gz).hexdigest()}  {len(gz)} Packages.gz",
]
open('Release', 'w', encoding='utf-8', newline='\n').write('\n'.join(lines) + '\n')
print(f"Built source index with {len(debs)} deb(s)")
"""#
        return Data(py.utf8)
    }
}
