import Foundation

/// Restrict both the redirect chain and the final response to GitHub's release hosts.
final class UpdateHTTP: NSObject, URLSessionDownloadDelegate, Sendable {
    static let manifestLimit = 128 * 1024
    static let imageLimit: Int64 = 64 * 1024 * 1024
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 180
        configuration.httpAdditionalHeaders = ["User-Agent": "StatJack-UpdateChecker"]
        return URLSession(configuration: configuration, delegate: UpdateHTTP(), delegateQueue: nil)
    }()

    static func accepts(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil, let host = url.host else { return false }
        return ["github.com", "release-assets.githubusercontent.com",
                "objects.githubusercontent.com", "github-releases.githubusercontent.com"].contains(host)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let count = task.taskDescription.flatMap(Int.init) ?? 0
        task.taskDescription = String(count + 1)
        guard count < 5, Self.accepts(request.url) else { completionHandler(nil); return }
        var next = request
        if task.originalRequest?.httpMethod == "HEAD" { next.httpMethod = "HEAD" }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if max(totalBytesWritten, totalBytesExpectedToWrite) > Self.imageLimit {
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // Downloads with completion handlers retain their temporary file in the handler.
    }

    static func check(_ response: HTTPURLResponse, asset: String? = nil) throws {
        if response.statusCode == 429 || response.statusCode == 503 {
            let hint = response.value(forHTTPHeaderField: "Retry-After")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let delay = hint.flatMap(Double.init) ?? hint.flatMap(formatter.date(from:))?.timeIntervalSinceNow ?? 60
            throw UpdateError.retryLater(delay.isFinite ? max(5, delay) : 60)
        }
        if response.statusCode == 404, let asset { throw UpdateError.missingAsset(asset) }
        guard response.statusCode == 200 else { throw UpdateError.badStatus(response.statusCode) }
    }

    static func request(url: URL, head: Bool) async throws -> (URL, Data) {
        guard accepts(url) else { throw UpdateError.badResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.httpMethod = head ? "HEAD" : "GET"
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, let final = http.url, accepts(final) else {
            throw UpdateError.badResponse
        }
        try check(http, asset: url.lastPathComponent == "latest" ? nil : url.lastPathComponent)
        if head {
            if url.pathExtension == "dmg", http.expectedContentLength > imageLimit { throw UpdateError.tooLarge }
            return (final, Data())
        }
        guard http.expectedContentLength <= manifestLimit else { throw UpdateError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < manifestLimit else { throw UpdateError.tooLarge }
            data.append(byte)
        }
        return (final, data)
    }
}
