import Foundation
import UIKit

/// Performs the web app's /api/sync requests. The page cannot: the server allows no cross-origin requests.
enum SyncClient {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func send(server: String, method: String, code: String, body: String) async throws -> (status: Int, body: String) {
        guard ["GET", "POST"].contains(method), let url = URL(string: server + "/api/sync") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !code.isEmpty { request.setValue("Bearer " + code, forHTTPHeaderField: "Authorization") }
        if method == "POST" { request.httpBody = Data(body.utf8) }

        // Lets a save finish when the phone is locked right after logging a set.
        let background = await UIApplication.shared.beginBackgroundTask(withName: "sync")
        defer { Task { @MainActor in UIApplication.shared.endBackgroundTask(background) } }
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
    }

    /// Never carries the sync code to another address.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
