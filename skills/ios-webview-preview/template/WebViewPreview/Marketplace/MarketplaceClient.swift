import Foundation

/// 只负责 HTTP 下载、缓存校验头和大小限制；manifest 解析与安装落盘由 store 负责。
final class MarketplaceClient: NSObject, URLSessionTaskDelegate {
    static let shared = MarketplaceClient()

    private let manifestLimit = MarketplaceManifestParser.maxManifestBytes
    private let scriptLimit = 10 * 1024 * 1024
    private var session: URLSession!

    override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }

    /// 静态源可能被 CDN 按 URL 缓存。每次加载/刷新都追加新的毫秒时间戳，
    /// 但只改实际请求 URL，不写回订阅地址，避免多次刷新叠加参数。
    static func appendingTimestamp(to url: URL, date: Date = Date()) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        let timestamp = String(Int64(date.timeIntervalSince1970 * 1000))
        if let query = components.percentEncodedQuery, !query.isEmpty {
            let separator = query.hasSuffix("&") ? "" : "&"
            components.percentEncodedQuery = query + separator + "timestamp=\(timestamp)"
        } else {
            components.percentEncodedQuery = "timestamp=\(timestamp)"
        }
        return components.url ?? url
    }

    func fetchManifest(
        from url: URL,
        etag: String?,
        lastModified: String?,
        completion: @escaping (Result<MarketplaceManifestResult, Error>) -> Void
    ) {
        do {
            try MarketplaceURLPolicy.validate(url)
        } catch {
            completion(.failure(error))
            return
        }

        let requestURL = Self.appendingTimestamp(to: url)
        var request = URLRequest(url: requestURL)
        request.httpMethod = "GET"
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(MarketplaceError.invalidResponse))
                return
            }
            if http.statusCode == 304 {
                completion(.success(.notModified))
                return
            }
            guard (200...299).contains(http.statusCode) else {
                completion(.failure(MarketplaceError.httpStatus(http.statusCode)))
                return
            }
            guard let data else {
                completion(.failure(MarketplaceError.invalidResponse))
                return
            }
            guard data.count <= self.manifestLimit else {
                completion(.failure(MarketplaceError.payloadTooLarge(limit: self.manifestLimit)))
                return
            }
            let resolvedURL = http.url ?? url
            do {
                try MarketplaceURLPolicy.validate(resolvedURL)
                let manifest = try MarketplaceManifestParser.parse(data)
                let response = MarketplaceManifestResponse(
                    manifest: manifest,
                    rawData: data,
                    resolvedURL: resolvedURL,
                    etag: http.value(forHTTPHeaderField: "ETag"),
                    lastModified: http.value(forHTTPHeaderField: "Last-Modified")
                )
                completion(.success(.success(response)))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    func fetchReleaseHistory(
        from url: URL,
        completion: @escaping (Result<(data: Data, resolvedURL: URL), Error>) -> Void
    ) {
        do {
            try MarketplaceURLPolicy.validate(url)
        } catch {
            completion(.failure(error))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(MarketplaceError.invalidResponse))
                return
            }
            guard (200...299).contains(http.statusCode) else {
                completion(.failure(MarketplaceError.httpStatus(http.statusCode)))
                return
            }
            guard let data else {
                completion(.failure(MarketplaceError.invalidResponse))
                return
            }
            guard data.count <= self.manifestLimit else {
                completion(.failure(MarketplaceError.payloadTooLarge(limit: self.manifestLimit)))
                return
            }
            completion(.success((data, http.url ?? url)))
        }.resume()
    }

    func downloadScript(
        from url: URL,
        expectedSize: Int?,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        do {
            try MarketplaceURLPolicy.validate(url)
        } catch {
            completion(.failure(error))
            return
        }
        if let expectedSize, expectedSize > scriptLimit {
            completion(.failure(MarketplaceError.payloadTooLarge(limit: scriptLimit)))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(MarketplaceError.invalidResponse))
                return
            }
            guard (200...299).contains(http.statusCode) else {
                completion(.failure(MarketplaceError.httpStatus(http.statusCode)))
                return
            }
            guard let data else {
                completion(.failure(MarketplaceError.invalidResponse))
                return
            }
            guard data.count <= self.scriptLimit else {
                completion(.failure(MarketplaceError.payloadTooLarge(limit: self.scriptLimit)))
                return
            }
            if let expectedSize, data.count != expectedSize {
                completion(.failure(MarketplaceError.sizeMismatch(
                    expected: expectedSize,
                    actual: data.count
                )))
                return
            }
            completion(.success(data))
        }.resume()
    }

    /// 禁止 HTTPS重定向到不受支持的明文地址。
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              (try? MarketplaceURLPolicy.validate(url)) != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
