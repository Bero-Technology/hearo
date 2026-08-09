import Foundation

/// Everything about *getting* a usable Soniox credential, separate from using one.
///
/// Two supported shapes:
///   - a long-lived API key held in this machine's keychain, or
///   - a token endpoint you run yourself, which mints short-lived keys. That is exactly what
///     audio_note's `/api/soniox-token` already does, so pointing Hearo at it means no
///     long-lived secret ever touches the client.
extension URL {
    /// A host that never leaves the machine, so http there is not a transport risk.
    var isLoopback: Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local")
    }
}

enum SonioxAuth {
    private static let temporaryKeyURL = URL(string: "https://api.soniox.com/v1/auth/temporary-api-key")!

    enum Failure: LocalizedError {
        case noCredential
        case rejected
        case endpoint(String)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .noCredential: return "还没有配置 Soniox API Key"
            case .rejected: return "这把 Key 被 Soniox 拒绝了"
            case .endpoint(let detail): return "Token 端点返回异常：\(detail)"
            case .network(let detail): return "连不上 Soniox：\(detail)"
            }
        }
    }

    /// The credential to open a websocket with.
    static func resolveKey(tokenEndpoint: String, storedKey: String) async throws -> String {
        let endpoint = tokenEndpoint.trimmingCharacters(in: .whitespaces)
        guard !endpoint.isEmpty else {
            guard !storedKey.isEmpty else { throw Failure.noCredential }
            return storedKey
        }
        guard let url = URL(string: endpoint), let scheme = url.scheme?.lowercased() else {
            throw Failure.endpoint("URL 不合法")
        }
        // ATS blocks plain http anyway, but it fails as an opaque network error somewhere deep in
        // URLSession. Saying so here is the difference between "fix your URL" and "debug my
        // network". Local development over http is the one case worth allowing.
        guard scheme == "https" || url.isLoopback else {
            throw Failure.endpoint("必须是 https")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw Failure.endpoint("HTTP \(status)") }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            // Accept both spellings so an existing audio_note deployment works unmodified.
            let key = (object["apiKey"] as? String) ?? (object["api_key"] as? String) ?? ""
            guard !key.isEmpty else { throw Failure.endpoint("响应里没有 apiKey") }
            return key
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.network(error.localizedDescription)
        }
    }

    /// Checks a key by asking Soniox to mint a 60s temporary key from it: a real round trip
    /// against the real service, so onboarding can say yes/no immediately instead of letting
    /// the first dictation fail mysteriously.
    static func validate(key: String) async -> Result<Void, Failure> {
        guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { return .failure(.noCredential) }
        var request = URLRequest(url: temporaryKeyURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "usage_type": "transcribe_websocket",
            "expires_in_seconds": 60,
        ])
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return .success(()) }
            if status == 401 || status == 403 { return .failure(.rejected) }
            return .failure(.network("HTTP \(status)"))
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }
}
