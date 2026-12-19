import Foundation
import UIKit
import UniformTypeIdentifiers

//  The two ways to have pages set anew (RewriteFormat.swift): Claude through the API with the user's key (the model
//  and strength of "Transkription": a model that reads pictures), or a chat by copy and paste – pictures and prompt
//  into the clipboard in one, the answer back by itself (ClipboardAnswer, its code) or with "Einsetzen". The key goes
//  only into the request's header (ClaudeAPI); never into a prompt, the clipboard, a log, an error text or a file.

enum RewriteAI {
    enum Way: String, CaseIterable, Identifiable {
        case api
        case chat

        var id: String { rawValue }

        var title: String {
            switch self {
            case .api: return tr("Mit Claude (API)")
            case .chat: return tr("Über einen Chat (Copy-and-paste)")
            }
        }

        var symbol: String {
            switch self {
            case .api: return "sparkles"
            case .chat: return "doc.on.clipboard"
            }
        }
    }

    /// The ways offered for "Sauber neu setzen", in order. The one place that decides it: the setting which AI ways
    /// are shown is to be read here.
    static func offeredWays() -> [Way] {
        (AIRoutes.current.offersAPI ? [.api] : []) + (AIRoutes.current.offersChat ? [.chat] : [])
    }

    /// Longest edge of a picture sent (as the transcription sends).
    static let pictureEdge = Transcription.pictureEdge

    /// The picture of a page as the AI gets it: as it will come out, but in colour or grey (the AI reads better
    /// without the black-and-white cut), at most `pictureEdge`.
    static func picture(_ page: ScanPage, folder: URL, crop: Bool) -> Data? {
        var page = page
        if page.mode == .blackWhite { page.mode = .grayLight }
        guard let rendered = ScanImaging.render(page, folder: folder, crop: crop, longEdge: pictureEdge) else { return nil }
        switch rendered {
        case let .jpeg(data, _, _): return data
        case .gray: return rendered.cgImage.flatMap { ScanImaging.jpeg($0, quality: 0.8) }
        }
    }

    /// The request body: the picture, then the task; the rules as the system prompt.
    static func body(picture: Data, model: String, effort: String?, maxTokens: Int) -> [String: Any] {
        var body: [String: Any] = [
            "model": model, "max_tokens": maxTokens, "stream": true,
            "thinking": ["type": "adaptive", "display": "summarized"],
            "system": RewriteFormat.systemPrompt,
            "messages": [["role": "user", "content": [
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": picture.base64EncodedString()]],
                ["type": "text", "text": RewriteFormat.task],
            ] as [[String: Any]]]],
        ]
        if let effort { body["output_config"] = ["effort": effort] }
        return body
    }

    enum Failure: LocalizedError {
        case request(Transcription.Failure)
        case answer(RewriteProblem)
        case picture
        case apple

        var errorDescription: String? {
            switch self {
            case let .request(failure):
                // The transcription's words name its own call; the rest says it right for this one too.
                if failure == .refused { return tr("Claude hat das Neusetzen abgelehnt. Das Foto bleibt, wie es ist.") }
                return tr("\(failure.message). Das Foto bleibt, wie es ist.")
            case let .answer(problem): return problem.errorDescription
            case .picture: return tr("Das Bild der Seite ließ sich nicht lesen.")
            case .apple: return AppleIntelligence.imagesMessage
            }
        }
    }

    /// One page set anew by Claude through the API.
    static func run(picture: Data, key: String) async -> Result<[RewriteBlock], Failure> {
        let choice = ClaudeUse.transcription.current
        if ClaudeModels.model(choice.model)?.provider == .apple { return .failure(.apple) }
        let room = max(ClaudeUse.transcription.maxTokens(choice.effort), 16_000)
        let outcome = await Transcription.request({ body(picture: picture, model: choice.model, effort: $0 ? choice.effort : nil, maxTokens: room) },
                                                  key: key)
        switch outcome {
        case let .failure(failure):
            return .failure(.request(failure))
        case let .success(result):
            switch RewriteFormat.parse(result.text, expected: 1) {
            case let .success(pages): return .success(pages[0])
            case let .failure(problem): return .failure(.answer(problem))
            }
        }
    }

    // MARK: Copy and paste

    /// Pictures and prompt into the clipboard in one (one paste puts all into the chat); from now on the answer with
    /// the code is waited for. The code.
    @MainActor
    static func copyChatRequest(pictures: [Data]) -> String {
        let code = ClipboardAnswer.newCode()
        let prompt = RewriteFormat.chatPrompt(pictures: pictures.count, code: code)
        UIPasteboard.general.setItems(pictures.map { [UTType.jpeg.identifier: $0] } + [[UTType.utf8PlainText.identifier: prompt]])
        ClipboardAnswer.expect(RewriteFormat.clipboardKind, code: code)
        ClipboardWatcher.markSeen()
        return code
    }
}
