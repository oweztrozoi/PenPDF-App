import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(UIKit)
import UIKit
#endif

/// One request to Claude's Messages API, for the review and the transcription alike, as the API documentation
/// describes it in November 2026 (platform.claude.com: streaming, errors, rate limits, migration to 2026-10-21).
/// Raw HTTP, since there is no Anthropic SDK for Swift; Foundation only, so the tests run it off the device.
///
/// The answer is streamed (server-sent events): it comes in pieces while Claude thinks and writes, so a long
/// one runs into no timeout sized for the whole answer and keeps the connection busy, where an idle one may be
/// dropped by a network. What counts is the silence between two pieces.
///
/// What is asked again: a request that never left the iPad, and one the API turned away with 429 or a 5xx
/// before answering (after `retry-after`, when it names a time). Never one that went out and then broke off or
/// fell silent: its answer may be paid for already.
enum ClaudeAPI {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    /// Takes no `temperature`, `top_p` or `top_k`: each of them is a 400 on every model.
    static let version = "2026-10-21"
    /// Longest silence between two pieces of the stream (pings included) before the connection counts as lost.
    static let idleTimeout: TimeInterval = 180
    /// Only a backstop: the most a model writes in one answer (128k tokens) takes well under two hours.
    static let totalTimeout: TimeInterval = 7200
    /// A `retry-after` longer than this is not waited for; the failure is reported instead.
    static let longestWait: TimeInterval = 30

    struct Usage: Equatable, Codable {
        var input = 0
        var output = 0
    }

    /// A stream that came to its end.
    struct Answer: Equatable {
        /// The text blocks in order; for a structured output, its JSON.
        var text = ""
        /// "end_turn", "max_tokens", "refusal", …; empty for a request ended at the first answer (`untilResponse`).
        var stopReason = ""
        /// The model that wrote the answer: after a server-side fallback, the one that took over.
        var model = ""
        /// Token counts as the stream reports them (the output count is the final, cumulative one).
        var usage = Usage()
        /// `stop_details.category` of a refusal, when it names one.
        var refusal: String?
    }

    /// An error as the API reports it. The key is cut out of the message.
    struct APIError: Equatable {
        var type: String
        var message: String
        /// `error.details.error_code`, e.g. "enforced_spend_limit_reached".
        var code: String?
        var retryAfter: TimeInterval?
    }

    /// How a request that went out lost its answer.
    enum Loss: String, Equatable, Codable {
        /// Nothing came for `idleTimeout`.
        case silence
        /// The connection broke off.
        case connection
        /// PenPDF was in the background longer than iPadOS let it finish.
        case background
        /// The whole answer took longer than `totalTimeout`.
        case tooLong
    }

    enum Failure: Error, Equatable {
        /// An error status before the answer began: nothing was written.
        case status(Int, APIError)
        /// An `error` event in the middle of the answer, e.g. "overloaded_error".
        case event(APIError)
        /// No connection to the API: nothing went out.
        case unreachable
        /// The request went out, then its answer was lost.
        case lost(Loss)
        case cancelled
    }

    /// Sends `body` once, streamed. `beta` goes into the `anthropic-beta` header. With `untilResponse` the request
    /// ends at the API's first answer: an empty `Answer` for 200, the error otherwise (what the key test needs).
    static func send(_ body: [String: Any], key: String, beta: String? = nil, endpoint: URL = endpoint,
                     idle: TimeInterval = idleTimeout, total: TimeInterval = totalTimeout,
                     untilResponse: Bool = false) async -> Result<Answer, Failure> {
        var body = body
        body["stream"] = true
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            return .failure(.status(0, APIError(type: "invalid_request_error", message: tr("Anfrage nicht lesbar"))))
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = idle
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(version, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("text/event-stream", forHTTPHeaderField: "accept")
        if let beta { request.setValue(beta, forHTTPHeaderField: "anthropic-beta") }
        request.httpBody = data
        let stream = ClaudeStreamTask(key: key, untilResponse: untilResponse)
#if canImport(UIKit)
        let grace = await ClaudeBackgroundGrace.begin(for: stream)
        let outcome = await stream.run(request, idle: idle, total: total)
        await grace.end()
        return outcome
#else
        return await stream.run(request, idle: idle, total: total)
#endif
    }

    /// `send`, and once more after each of `waits` while `delay` allows it.
    static func request(_ body: [String: Any], key: String, beta: String? = nil, endpoint: URL = endpoint,
                        waits: [TimeInterval] = [2, 6], idle: TimeInterval = idleTimeout, total: TimeInterval = totalTimeout,
                        untilResponse: Bool = false) async -> Result<Answer, Failure> {
        var attempt = 0
        while true {
            let outcome = await send(body, key: key, beta: beta, endpoint: endpoint, idle: idle, total: total, untilResponse: untilResponse)
            guard case let .failure(failure) = outcome, attempt < waits.count,
                  let wait = delay(after: failure, planned: waits[attempt]) else { return outcome }
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            if Task.isCancelled { return outcome }
            attempt += 1
        }
    }

    /// How long to wait before asking again after `failure`; nil: not again. Only what cannot have been paid for
    /// is asked again: no connection, or 429 and 5xx before the answer began.
    static func delay(after failure: Failure, planned: TimeInterval) -> TimeInterval? {
        switch failure {
        case .unreachable:
            return planned
        case let .status(status, error) where status == 429 || (500...599).contains(status):
            // A spend limit reached keeps failing until access resumes.
            if error.code == "enforced_spend_limit_reached" { return nil }
            guard let after = error.retryAfter else { return planned }
            return after <= longestWait ? max(after, 0) : nil
        default:
            return nil
        }
    }
}

/// Reads the server-sent events of a Messages stream, piece by piece as they arrive: the text of the text blocks,
/// the stop reason, the token counts and the model (also one that took over after a server-side fallback).
/// Unknown events are skipped, as the API's versioning asks.
struct ClaudeStreamReader {
    private var buffer = Data()
    private var name = ""
    private var lines: [String] = []
    private(set) var answer = ClaudeAPI.Answer()
    /// `message_stop` came: the answer is complete.
    private(set) var stopped = false
    private(set) var error: ClaudeAPI.APIError?
    /// Thinking blocks begun.
    private(set) var thinking = 0

    mutating func feed(_ chunk: Data) {
        buffer.append(chunk)
        // A line ends at a newline byte, which never lies inside a character of several bytes.
        while let end = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<end]
            if line.last == 0x0D { line = line.dropLast() }
            let text = String(decoding: line, as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...end)
            take(text)
        }
    }

    /// The stream ended: an event without its closing blank line still counts.
    mutating func finish() {
        if !buffer.isEmpty {
            let text = String(decoding: buffer, as: UTF8.self)
            buffer.removeAll()
            take(text)
        }
        take("")
    }

    private mutating func take(_ line: String) {
        guard !line.isEmpty else { return dispatch() }
        if line.hasPrefix(":") { return }
        let field: Substring, value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            let rest = line[line.index(after: colon)...]
            value = rest.first == " " ? rest.dropFirst() : rest
        } else {
            field = line[...]
            value = ""
        }
        switch field {
        case "event": name = String(value)
        case "data": lines.append(String(value))
        default: break
        }
    }

    private mutating func dispatch() {
        defer { name = ""; lines = [] }
        guard !lines.isEmpty, error == nil, !stopped,
              let json = (try? JSONSerialization.jsonObject(with: Data(lines.joined(separator: "\n").utf8))) as? [String: Any] else { return }
        switch json["type"] as? String ?? name {
        case "message_start":
            let message = json["message"] as? [String: Any] ?? [:]
            if let model = message["model"] as? String { answer.model = model }
            count(message["usage"])
        case "content_block_start":
            let block = json["content_block"] as? [String: Any] ?? [:]
            switch block["type"] as? String {
            case "text": answer.text += block["text"] as? String ?? ""
            case "thinking", "redacted_thinking": thinking += 1
            case "fallback":
                // Where one model's output gives way to the next.
                if let model = (block["to"] as? [String: Any])?["model"] as? String { answer.model = model }
            default: break
            }
        case "content_block_delta":
            let delta = json["delta"] as? [String: Any] ?? [:]
            if delta["type"] as? String == "text_delta" { answer.text += delta["text"] as? String ?? "" }
        case "message_delta":
            let delta = json["delta"] as? [String: Any] ?? [:]
            if let reason = delta["stop_reason"] as? String { answer.stopReason = reason }
            if let details = delta["stop_details"] as? [String: Any] {
                answer.refusal = details["category"] as? String ?? answer.refusal
            }
            count(json["usage"])
        case "message_stop":
            stopped = true
        case "error":
            let body = json["error"] as? [String: Any] ?? [:]
            error = ClaudeAPI.APIError(type: body["type"] as? String ?? "error", message: body["message"] as? String ?? "",
                                       code: (body["details"] as? [String: Any])?["error_code"] as? String)
        default:
            break
        }
    }

    /// Token counts are cumulative; after a fallback the entry of the model that served names it.
    private mutating func count(_ value: Any?) {
        guard let usage = value as? [String: Any] else { return }
        if let input = usage["input_tokens"] as? Int { answer.usage.input = input }
        if let output = usage["output_tokens"] as? Int { answer.usage.output = output }
        let iterations = usage["iterations"] as? [[String: Any]] ?? []
        if let served = iterations.last(where: { $0["type"] as? String == "fallback_message" })?["model"] as? String {
            answer.model = served
        }
    }
}

/// One streamed request on a session of its own, read by URLSession's delegate calls (which work the same on
/// the device and in the Linux tests). URLSession's request timeout is the silence allowed between two pieces
/// of data; the whole answer is bounded here (Foundation on Linux ignores the resource timeout).
final class ClaudeStreamTask: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let key: String
    private let untilResponse: Bool
    private var reader = ClaudeStreamReader()
    private var status: Int?
    private var retryAfter: TimeInterval?
    private var errorBody = Data()
    private var sent: Int64 = 0
    private var stoppedFor: ClaudeAPI.Loss?
    private var leftScreen = false
    private var done = false
    private var cancelled = false
    private var continuation: CheckedContinuation<Result<ClaudeAPI.Answer, ClaudeAPI.Failure>, Never>?
    private var task: URLSessionDataTask?

    init(key: String, untilResponse: Bool) {
        self.key = key
        self.untilResponse = untilResponse
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func run(_ request: URLRequest, idle: TimeInterval, total: TimeInterval) async -> Result<ClaudeAPI.Answer, ClaudeAPI.Failure> {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = idle
        // Later than the bound below, which says what happened.
        configuration.timeoutIntervalForResource = total + 60
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let task = session.dataTask(with: request)
                let go = locked { () -> Bool in
                    self.continuation = continuation
                    self.task = task
                    return !cancelled
                }
                if go {
                    task.resume()
                    DispatchQueue.global().asyncAfter(deadline: .now() + total) { [weak self] in self?.stop(.tooLong) }
                } else {
                    task.cancel()
                    finish(.failure(.cancelled))
                }
            }
        } onCancel: {
            self.stop(nil)
        }
    }

    /// Ends the request; `loss` says why, nil when it was called off.
    func stop(_ loss: ClaudeAPI.Loss?) {
        let task = locked { () -> URLSessionDataTask? in
            if loss != nil { stoppedFor = loss } else { cancelled = true }
            return self.task
        }
        task?.cancel()
    }

    /// PenPDF left the screen while the request runs.
    func noteBackground() { locked { leftScreen = true } }

    private func finish(_ outcome: Result<ClaudeAPI.Answer, ClaudeAPI.Failure>) {
        let resume = locked { () -> CheckedContinuation<Result<ClaudeAPI.Answer, ClaudeAPI.Failure>, Never>? in
            guard !done else { return nil }
            done = true
            defer { continuation = nil }
            return continuation
        }
        resume?.resume(returning: outcome)
    }

    private func cut(_ text: String) -> String {
        key.isEmpty ? text : text.replacingOccurrences(of: key, with: "•••")
    }

    /// The error of a status other than 200, from its JSON body.
    private func statusFailure(_ status: Int) -> ClaudeAPI.Failure {
        let json = (try? JSONSerialization.jsonObject(with: errorBody)) as? [String: Any]
        let error = json?["error"] as? [String: Any]
        let message = error?["message"] as? String ?? String(decoding: errorBody.prefix(300), as: UTF8.self)
        return .status(status, ClaudeAPI.APIError(type: error?["type"] as? String ?? "", message: cut(String(message.prefix(300))),
                                                  code: (error?["details"] as? [String: Any])?["error_code"] as? String,
                                                  retryAfter: retryAfter))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        locked { sent = max(sent, totalBytesSent) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        locked {
            self.status = status
            retryAfter = http?.value(forHTTPHeaderField: "retry-after").flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
        }
        completionHandler(.allow)
        if status == 200, untilResponse {
            finish(.success(ClaudeAPI.Answer()))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let failure = locked { () -> ClaudeAPI.Failure? in
            guard status == 200 else {
                if errorBody.count < 65_536 { errorBody.append(data) }
                return nil
            }
            reader.feed(data)
            guard var error = reader.error else { return nil }
            error.message = cut(error.message)
            return .event(error)
        }
        if let failure {
            finish(.failure(failure))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let outcome = locked { () -> Result<ClaudeAPI.Answer, ClaudeAPI.Failure> in
            let sent = max(self.sent, task.countOfBytesSent)
            if let error {
                let code = (error as? URLError)?.code
                if let stoppedFor { return .failure(.lost(stoppedFor)) }
                if cancelled { return .failure(.cancelled) }
                if let status, status != 200 { return .failure(statusFailure(status)) }
                // Nothing of the request left the iPad: safe to send again.
                if status == nil, sent == 0 || ClaudeStreamTask.unconnected.contains(code ?? .unknown) { return .failure(.unreachable) }
                if leftScreen { return .failure(.lost(.background)) }
                return .failure(.lost(code == .timedOut ? .silence : .connection))
            }
            guard let status else { return .failure(.lost(.connection)) }
            guard status == 200 else { return .failure(statusFailure(status)) }
            reader.finish()
            if var error = reader.error {
                error.message = cut(error.message)
                return .failure(.event(error))
            }
            // Without `message_stop` the stream broke off before the answer was complete.
            guard reader.stopped else { return .failure(.lost(leftScreen ? .background : .connection)) }
            return .success(reader.answer)
        }
        finish(outcome)
    }

    /// Errors that mean no connection was made.
    private static let unconnected: Set<URLError.Code> = [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                                                          .notConnectedToInternet, .internationalRoamingOff, .dataNotAllowed]
}

#if canImport(UIKit)
/// The short while iPadOS lets a request finish when PenPDF leaves the screen in the middle of an answer, so a
/// quick switch to another app does not throw a paid answer away. When that time runs out the request is ended
/// and says why.
@MainActor
final class ClaudeBackgroundGrace {
    private var id = UIBackgroundTaskIdentifier.invalid
    private var observer: NSObjectProtocol?

    static func begin(for stream: ClaudeStreamTask) -> ClaudeBackgroundGrace {
        let grace = ClaudeBackgroundGrace()
        grace.id = UIApplication.shared.beginBackgroundTask(withName: "Claude") { [weak grace] in
            stream.stop(.background)
            MainActor.assumeIsolated { grace?.end() }
        }
        grace.observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                object: nil, queue: .main) { _ in stream.noteBackground() }
        return grace
    }

    func end() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
        id = .invalid
    }
}
#endif
