import Foundation
import GomuksProtocol

public enum ExecResult: Sendable, Equatable {
    case ok(JSONValue)
    /// gomuks ran the command and it failed (HTTP 418), or the request was rejected (4xx/5xx).
    case commandError(status: Int, errcode: String?, message: String)
    /// Never got an answer. A write may or may not have run: see `TransportError.neverReachedServer`.
    case networkError(TransportError)
}

/// The envelope that lets gomuks recognise a repeated command: it answers a repeat of `txnID` with the
/// first attempt's result instead of running it again, while `startTs` is under ~2.5 minutes old.
public struct ExecEnvelope: Sendable, Equatable {
    public var txnID: String
    public var startTs: Int64

    public init(txnID: String, startTs: Int64) {
        self.txnID = txnID
        self.startTs = startTs
    }

    public static func newTxnID() -> String { "imuks-" + UUID().uuidString.lowercased() }
}

/// `POST /_gomuks/exec/{command}`: gomuks' commands over plain HTTP.
public struct ExecClient: Sendable {
    private let client: GomuksClient
    private let clock: @Sendable () -> Int64
    private let retryDelays: [Duration]

    public init(
        client: GomuksClient,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        retryDelays: [Duration] = [.milliseconds(500), .milliseconds(1500), .seconds(4)]
    ) {
        self.client = client
        self.clock = clock
        self.retryDelays = retryDelays
    }

    /// A command without side effects: retried as it is.
    public func read(_ command: String, _ params: JSONObject = [:]) async -> ExecResult {
        await retrying(command, params, nil)
    }

    /// A command with side effects: every retry goes under the same envelope, so it runs once.
    public func write(_ command: String, _ params: JSONObject = [:]) async -> ExecResult {
        await retrying(command, params, ExecEnvelope(txnID: ExecEnvelope.newTxnID(), startTs: clock()))
    }

    /// One attempt, no retries, under the caller's envelope: for the outbox, which keeps it across attempts
    /// and app launches, and decides itself when to try again.
    public func once(_ command: String, _ params: JSONObject, _ envelope: ExecEnvelope?) async -> ExecResult {
        let query = envelope.map { [("txn_id", $0.txnID), ("start_ts", String($0.startTs))] } ?? []
        do {
            let response = try await client.send(
                "POST",
                { $0.gomuks("exec", command, query: query) },
                headers: ["Content-Type": "application/json"],
                body: Array(JSONValue.object(params).serialized.utf8)
            )
            let json = try? JSONValue(parsing: response.body)
            if response.isSuccess {
                if response.body.isEmpty { return .ok(.null) }
                // It ran, but the answer is unusable: don't claim to know the outcome.
                guard let json else {
                    return .networkError(TransportError("Unreadable response", neverReachedServer: false))
                }
                return .ok(json)
            }
            return .commandError(
                status: response.status,
                errcode: json?["errcode"]?.string,
                message: json?["error"]?.string ?? response.errorText
            )
        } catch let error as TransportError {
            return .networkError(error)
        } catch {
            return .networkError(TransportError("Cancelled", neverReachedServer: false))
        }
    }

    private func retrying(_ command: String, _ params: JSONObject, _ envelope: ExecEnvelope?) async -> ExecResult {
        var result = await once(command, params, envelope)
        for delay in retryDelays where result.isWorthRetrying {
            guard (try? await Task.sleep(for: delay)) != nil else { break } // cancelled
            result = await once(command, params, envelope)
        }
        return result
    }
}

extension ExecResult {
    /// No answer, or a proxy answering for a gomuks that didn't.
    fileprivate var isWorthRetrying: Bool {
        switch self {
        case .ok: false
        case .networkError: true
        case .commandError(let status, _, _): [502, 503, 504].contains(status)
        }
    }
}
