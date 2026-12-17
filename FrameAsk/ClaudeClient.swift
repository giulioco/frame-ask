import Foundation

/// Minimal Claude Messages API client (Swift has no official Anthropic SDK, so this is plain HTTPS).
struct ClaudeClient {
    struct Model: Identifiable, Hashable {
        let id: String
        let name: String
        let note: String
        /// Whether the API can retry a declined request on another model (server-side fallbacks).
        let supportsFallbacks: Bool
    }

    static let models: [Model] = [
        Model(id: "claude-opus-5-5", name: "Claude Opus 5.5", note: "Smartest", supportsFallbacks: true),
        Model(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", note: "Balanced", supportsFallbacks: true),
        Model(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", note: "Fastest and cheapest", supportsFallbacks: false),
    ]
    static let defaultModel = "claude-opus-5-5"

    static let defaultQuestion = "What am I looking at? Tell me the most useful thing to know about it."

    static let systemPrompt = """
    You are a helpful assistant built into smart glasses. The user tapped their glasses, which took \
    a photo of what they are looking at, and asked the question below. Your reply is shown on a tiny \
    display in their field of view, so:
    - Answer in at most 30 words. Shorter is better.
    - Plain text only: no markdown, lists, emoji or headings.
    - Lead with the answer itself; don't describe the photo unless that is the answer.
    - If the photo is too dark or blurry to tell, say so in a few words.
    """

    let apiKey: String
    let model: String
    let question: String

    enum ClaudeError: LocalizedError {
        case http(Int, String)
        case refused
        case empty

        var errorDescription: String? {
            switch self {
            case let .http(code, message): "API error \(code): \(message)"
            case .refused: "Claude declined to answer"
            case .empty: "Empty answer"
            }
        }
    }

    func ask(jpeg: Data) async throws -> String {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 4096,
            "system": Self.systemPrompt,
            "output_config": ["effort": "low"],
            "messages": [[
                "role": "user",
                "content": [
                    [
                        "type": "image",
                        "source": [
                            "type": "base64",
                            "media_type": "image/jpeg",
                            "data": jpeg.base64EncodedString(),
                        ],
                    ],
                    ["type": "text", "text": question],
                ],
            ]],
        ]

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")

        if Self.models.first(where: { $0.id == model })?.supportsFallbacks == true {
            // If the safety classifiers decline, the API retries on a suitable model in the same call.
            body["fallbacks"] = "default"
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (json["error"] as? [String: Any])?["message"] as? String
                ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw ClaudeError.http(status, message)
        }

        if json["stop_reason"] as? String == "refusal" { throw ClaudeError.refused }

        let text = (json["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ClaudeError.empty }
        return text
    }
}
