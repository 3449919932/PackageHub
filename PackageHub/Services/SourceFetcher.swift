import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum SourceService {
    static func normalizedBase(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func fetchPackages(baseUrl: String) async throws -> [SourcePackage] {
        let base = normalizedBase(baseUrl)
        guard let plainURL = URL(string: base + "/Packages") else { throw SourceError.badURL }

        let (data, response) = try await URLSession.shared.data(from: plainURL)
        guard let http = response as? HTTPURLResponse else { throw SourceError.parseFailed }

        if http.statusCode == 200, let text = String(data: data, encoding: .utf8) {
            return SourceParser.parse(text)
        }

        if http.statusCode == 404 {
            guard let gzURL = URL(string: base + "/Packages.gz") else { throw SourceError.badURL }
            let (gzData, gzResponse) = try await URLSession.shared.data(from: gzURL)
            guard let gzHttp = gzResponse as? HTTPURLResponse else { throw SourceError.parseFailed }
            guard gzHttp.statusCode == 200 else { throw SourceError.notFound }
            guard let unzipped = gunzip(gzData) else { throw SourceError.parseFailed }
            guard let text = String(data: unzipped, encoding: .utf8) else { throw SourceError.parseFailed }
            return SourceParser.parse(text)
        }

        throw SourceError.http(http.statusCode)
    }
}
