//
//  AIClient.swift
//  Memora
//
//  The iOS app talks only to Memora's Daily Summary endpoint. Provider/model
//  selection and credentials remain backend-only implementation details.
//

import Foundation

protocol AIClient: Sendable {
    func generateDailySummary(_ request: DailySummaryRequest) async throws -> DailySummaryResponse
    func isReachable() async -> Bool
}

struct HTTPAIClient: AIClient {
    private let config: AppConfig
    private let session: URLSession
    private let maxRequestBytes = 240_000

    init(config: AppConfig = .current, session: URLSession? = nil) {
        self.config = config

        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = config.aiRequestTimeout
            configuration.timeoutIntervalForResource = config.aiRequestTimeout * 1.5
            configuration.waitsForConnectivity = false
            configuration.httpAdditionalHeaders = [
                "Content-Type": "application/json",
                "Accept": "application/json",
                "X-Memora-Schema-Version": String(DailySummaryResponse.schemaVersion)
            ]
            self.session = URLSession(configuration: configuration)
        }
    }

    func generateDailySummary(_ payload: DailySummaryRequest) async throws -> DailySummaryResponse {
        guard config.isBackendConfigured else { throw AIError.backendMisconfigured }
        guard !payload.notes.isEmpty else { throw AIError.emptyDay }

        let encoded = try JSONEncoder().encode(payload)
        guard encoded.count <= maxRequestBytes else { throw AIError.requestTooLarge }

        var request = URLRequest(url: config.dailySummaryURL)
        request.httpMethod = "POST"
        request.httpBody = encoded
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(String(DailySummaryResponse.schemaVersion), forHTTPHeaderField: "X-Memora-Schema-Version")

        // Deliberately no persistent device identifier is transmitted. The
        // Worker performs coarse abuse protection from Cloudflare request
        // metadata and content-hash idempotency instead.

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw AIError.cancelled
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                throw AIError.offline
            case .timedOut:
                throw AIError.timedOut
            case .cancelled:
                // The app stopped the request; the service did nothing wrong.
                throw AIError.cancelled
            default:
                throw AIError.backendUnavailable
            }
        } catch {
            throw AIError.backendUnavailable
        }

        guard let http = response as? HTTPURLResponse else {
            throw AIError.backendUnavailable
        }

        guard (200..<300).contains(http.statusCode) else {
            throw Self.mapBackendError(
                statusCode: http.statusCode,
                retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After"),
                data: data
            )
        }

        do {
            let decoded = try JSONDecoder().decode(DailySummaryResponse.self, from: data)
            guard decoded.schemaVersion == DailySummaryResponse.schemaVersion else {
                throw AIError.unsupportedSchema(decoded.schemaVersion)
            }
            guard decoded.date == payload.date else { throw AIError.malformedResponse }
            return decoded
        } catch let error as AIError {
            throw error
        } catch {
            Log.error(Log.ai, "Daily Summary response failed to decode (\(data.count) bytes)")
            throw AIError.malformedResponse
        }
    }

    func isReachable() async -> Bool {
        guard config.isBackendConfigured else { return false }
        var request = URLRequest(url: config.healthURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 4
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200..<300).contains(http.statusCode)
        } catch {
            return false
        }
    }

    static func mapBackendError(
        statusCode: Int,
        retryAfterHeader: String?,
        data: Data
    ) -> AIError {
        let envelope = try? JSONDecoder().decode(BackendErrorEnvelope.self, from: data)
        let code = envelope?.error.code
        let retryAfter = retryAfterHeader.flatMap(Double.init) ?? envelope?.error.retryAfter

        switch code {
        case "model_unavailable": return .modelUnavailable
        case "provider_unauthorized": return .backendMisconfigured
        case "content_filtered": return .contentFiltered
        case "malformed_response": return .malformedResponse
        case "timeout": return .timedOut
        case "request_too_large": return .requestTooLarge
        case "rate_limited": return .rateLimited(retryAfter: retryAfter)
        case "content_hash_mismatch": return .contentHashMismatch
        case "invalid_request", "invalid_json": return .invalidRequest
        case "provider_error", "internal_error", "service_busy", "rate_limit_unavailable":
            return .backendUnavailable
        default:
            break
        }

        switch statusCode {
        case 413: return .requestTooLarge
        case 422: return .contentFiltered
        case 429: return .rateLimited(retryAfter: retryAfter)
        case 502, 503: return .backendUnavailable
        case 504: return .timedOut
        default: return .server(status: statusCode)
        }
    }

    private struct BackendErrorEnvelope: Decodable {
        let error: BackendError
    }

    private struct BackendError: Decodable {
        let code: String
        let retryAfter: TimeInterval?
    }
}
