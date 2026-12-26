import Foundation

public enum APIError: Error, Equatable {
    case badServerURL
    case unreachable(String)
    case badPassword
    case badTwoFactor
    case badNewDeviceCode
    case rateLimited
    case sessionEnded
    case unauthorized
    /// The item was changed elsewhere since it was read.
    case conflict
    case refused(String)
    case status(Int)
    case unreadable
}

public struct Tokens: Codable, Equatable, Sendable {
    public var access: String
    public var refresh: String

    /// A token whose expiry cannot be read counts as spent: a refresh costs one request.
    func spent(now: Date = .now, margin: TimeInterval = 60) -> Bool {
        let parts = access.split(separator: ".")
        guard parts.count == 3, let data = Data(base64URL: String(parts[1])),
              let exp = (try? JSON.parse(data))?["exp"].int else { return true }
        return Double(exp) <= now.timeIntervalSince1970 + margin
    }
}

public enum SecondFactor: Sendable {
    case code(provider: Int, token: String, remember: Bool)
    case remembered(String)
}

/// Who hears how much of a file has left the phone, from 0 to 1.
public enum UploadProgress {
    @TaskLocal public static var report: (@Sendable (Double) -> Void)?
}

/// Refuses redirects: a password hash or a token must not follow one to another host.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    private let report: (@Sendable (Double) -> Void)?
    init(report: (@Sendable (Double) -> Void)? = nil) { self.report = report }

    func urlSession(_: URLSession, task _: URLSessionTask, didSendBodyData _: Int64, totalBytesSent sent: Int64, totalBytesExpectedToSend all: Int64) {
        if all > 0 { report?(Double(sent) / Double(all)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// Plain requests, the same for every kind of server.
struct HTTP: Sendable {
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func send(_ method: String, _ url: URL, body: Data? = nil, headers: [String: String] = [:]) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        do {
            let (data, response) = try await session.data(for: request, delegate: NoRedirects(report: UploadProgress.report))
            guard let http = response as? HTTPURLResponse else { throw APIError.unreadable }
            return (http.statusCode, data)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw APIError.unreachable(error.localizedDescription)
        }
    }

    /// Path segments come from server ids: none may walk the path.
    static func path(_ base: URL, _ segments: [String]) throws -> URL {
        guard segments.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else {
            throw APIError.badServerURL
        }
        return base.appending(path: segments.joined(separator: "/"))
    }
}
