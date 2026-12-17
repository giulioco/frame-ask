import SwiftUI
import UIKit

struct Exchange: Identifiable {
    let id = UUID()
    let date = Date()
    let photo: UIImage?
    let question: String
    var answer: String?
    var error: String?
}

/// Glue between the glasses and Claude: photo in, answer out.
@MainActor
final class AppModel: ObservableObject {
    @Published var history: [Exchange] = []
    @Published var busy = false

    let frame = FrameConnection()

    @AppStorage("model") var model = ClaudeClient.defaultModel
    @AppStorage("question") var question = ClaudeClient.defaultQuestion
    @AppStorage("rotatePhotos") var rotatePhotos = true

    init() {
        frame.onImage = { [weak self] jpeg in
            self?.handle(photo: jpeg)
        }
    }

    var hasAPIKey: Bool { Keychain.apiKey() != nil }

    func askNow() {
        Task {
            do { try await frame.requestCapture() } catch { record(error: error, photo: nil) }
        }
    }

    private func handle(photo jpeg: Data) {
        // Keep running for a while if the phone is locked: Bluetooth woke us up in the background.
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ask-claude") {
            UIApplication.shared.endBackgroundTask(backgroundTask)
        }

        Task {
            defer { UIApplication.shared.endBackgroundTask(backgroundTask) }
            let photo = prepare(jpeg)
            var exchange = Exchange(photo: photo.image, question: question)
            busy = true
            defer { busy = false }

            guard let apiKey = Keychain.apiKey() else {
                exchange.error = "Add your Anthropic API key in Settings"
                history.insert(exchange, at: 0)
                try? await frame.showStatus("Add API key in the app")
                return
            }

            do {
                let client = ClaudeClient(apiKey: apiKey, model: model, question: question)
                let answer = try await client.ask(jpeg: photo.jpeg)
                exchange.answer = answer
                history.insert(exchange, at: 0)
                try await frame.show(pages: TextLayout.pages(for: answer))
            } catch {
                exchange.error = error.localizedDescription
                history.insert(exchange, at: 0)
                try? await frame.showStatus(shortMessage(for: error))
            }
        }
    }

    /// Frame's camera sensor is mounted sideways; Brilliant's SDK tags photos as rotated 90°.
    private func prepare(_ jpeg: Data) -> (image: UIImage?, jpeg: Data) {
        guard let original = UIImage(data: jpeg) else { return (nil, jpeg) }
        guard rotatePhotos, let cg = original.cgImage else { return (original, jpeg) }
        let rotated = UIImage(cgImage: cg, scale: 1, orientation: .left)
        let renderer = UIGraphicsImageRenderer(size: rotated.size, format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }())
        let upright = renderer.image { _ in rotated.draw(at: .zero) }
        return (upright, upright.jpegData(compressionQuality: 0.85) ?? jpeg)
    }

    private func shortMessage(for error: Error) -> String {
        switch error {
        case ClaudeClient.ClaudeError.http(401, _): "API key not valid"
        case ClaudeClient.ClaudeError.http(429, _): "Rate limited, retry"
        case ClaudeClient.ClaudeError.refused: "Can't help with that"
        case let error as URLError where error.code == .notConnectedToInternet: "Phone offline"
        default: "Error - see app"
        }
    }

    private func record(error: Error, photo: UIImage?) {
        history.insert(Exchange(photo: photo, question: question, error: error.localizedDescription), at: 0)
    }
}
