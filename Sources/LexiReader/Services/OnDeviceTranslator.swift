import Foundation
import SwiftUI
import LexiReaderCore
#if canImport(Translation)
import Translation
#endif

/// Free offline translation with Apple's Translation framework (iOS 18+).
///
/// A `TranslationSession` can only be obtained inside a view's `.translationTask`, so a
/// hidden `TranslationHost` view keeps one session alive and serves requests queued here.
/// The first use may show the system sheet to download the en→uk/ru language pack.
@MainActor
final class OnDeviceTranslator: ObservableObject {
    struct Unavailable: Error {}

    private struct Pending {
        let text: String
        let continuation: CheckedContinuation<String, Error>
    }

    @Published fileprivate(set) var target: TranslationLanguage = .uk
    /// Increments to make the host start a session (only once something is asked).
    @Published fileprivate(set) var generation = 0
    private var queue: [Pending] = []
    private var wake: CheckedContinuation<Void, Never>?
    private var serving = false

    /// iOS 18+ on a real device (the simulator has no translation models).
    var isSupportedOS: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        if #available(iOS 18.0, *) { return true }
        return false
        #endif
    }

    func translate(_ text: String, to language: TranslationLanguage, timeout: Duration = .seconds(20)) async throws -> String {
        guard isSupportedOS, !text.isEmpty else { throw Unavailable() }
        if language != target || !serving {
            target = language
            generation += 1
        }
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { @MainActor in
                try await withCheckedThrowingContinuation { continuation in
                    self.queue.append(Pending(text: text, continuation: continuation))
                    self.wake?.resume()
                    self.wake = nil
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw Unavailable()
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    #if canImport(Translation)
    /// Runs inside the host's translation task until it is cancelled.
    @available(iOS 18.0, *)
    fileprivate func serve(_ session: TranslationSession) async {
        serving = true
        defer { serving = false }
        while !Task.isCancelled {
            if queue.isEmpty {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        if self.queue.isEmpty && !Task.isCancelled { self.wake = continuation } else { continuation.resume() }
                    }
                } onCancel: {
                    Task { @MainActor in self.wake?.resume(); self.wake = nil }
                }
                continue
            }
            let request = queue.removeFirst()
            do {
                let response = try await session.translate(request.text)
                request.continuation.resume(returning: response.targetText)
            } catch {
                request.continuation.resume(throwing: error)
            }
        }
        // Fail whatever is left so callers fall back to other sources.
        for request in queue { request.continuation.resume(throwing: Unavailable()) }
        queue = []
    }
    #endif
}

/// Invisible view that owns the translation session. Placed once in the root view.
struct TranslationHost: View {
    @ObservedObject var translator: OnDeviceTranslator

    var body: some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *) {
            HostBody(translator: translator)
        } else {
            Color.clear.frame(width: 0, height: 0)
        }
        #else
        Color.clear.frame(width: 0, height: 0)
        #endif
    }
}

#if canImport(Translation)
@available(iOS 18.0, *)
private struct HostBody: View {
    @ObservedObject var translator: OnDeviceTranslator
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .translationTask(configuration) { session in
                await translator.serve(session)
            }
            .onChange(of: translator.generation) {
                let target = Locale.Language(identifier: translator.target.rawValue)
                if configuration?.target == target {
                    configuration?.invalidate()
                } else {
                    configuration = TranslationSession.Configuration(source: Locale.Language(identifier: "en"), target: target)
                }
            }
    }
}
#endif
