import Foundation
import Observation
import LexiReaderCore
import LexiReaderStorage

/// Optional in-app book preparation through the Claude API (the main path is the
/// subscription workflow, docs/TRANSLATION_WORKFLOW.md). Uses the same prompts and checks,
/// stores every finished chunk in `jobs/<work>-<level>/`, so an interrupted job resumes.
@MainActor
@Observable
final class PreparationService {
    enum State: Equatable {
        case idle
        case running
        case failed(String)
        case finished
    }

    struct Job: Equatable {
        var workID: String
        var title: String
        var level: String
        var done: Int
        var total: Int
        var spent: Double
        var state: State
    }

    private(set) var job: Job?
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored var onFinished: ((LexiBook) -> Void)?

    init(directory: URL) {
        self.directory = directory
    }

    var isRunning: Bool { job?.state == .running }

    private func jobDirectory(_ workID: String, _ level: String) -> URL {
        directory.appendingPathComponent("\(workID)-\(level.lowercased())")
    }

    /// Chunks already done for this work and level (to show "resume").
    func doneCount(workID: String, level: String) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: jobDirectory(workID, level), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" && $0.lastPathComponent != "source.json" }.count
    }

    func start(source: SourceDocument, level: String, client: AnthropicClient) {
        guard !isRunning else { return }
        let folder = jobDirectory(source.workID, level)
        try? JSONFile.write(source, to: folder.appendingPathComponent("source.json"))
        let chunks = ChunkPlanner.plan(source)
        job = Job(workID: source.workID, title: source.title, level: level, done: 0, total: chunks.count, spent: 0, state: .running)
        task = Task { await run(source: source, chunks: chunks, level: level, client: client, folder: folder) }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if job?.state == .running { job?.state = .idle }
    }

    func dismiss() {
        if !isRunning { job = nil }
    }

    private func run(source: SourceDocument, chunks: [PreparationChunk], level: String, client: AnthropicClient, folder: URL) async {
        let system = PromptLibrary.adaptationSystem(level: level, sourceLanguage: source.language)
        var results: [ChunkResult] = []
        var knownKeys: [String] = []
        for chunk in chunks {
            if Task.isCancelled { return }
            let file = folder.appendingPathComponent("\(chunk.id).json")
            if let saved = JSONFile.read(ChunkResult.self, from: file) {
                results.append(saved)
                knownKeys += (saved.lexicon ?? [:]).keys.filter { !knownKeys.contains($0) }
                job?.done = results.count
                continue
            }
            var message = PromptLibrary.adaptationChunk(chunk, document: source, level: level, knownKeys: knownKeys)
            var attempt = 0
            while true {
                attempt += 1
                do {
                    let completion = try await client.complete(system: system, user: message, maxTokens: 32_000,
                                                               effort: "medium", cacheSystem: true)
                    job?.spent += cost(completion, model: client.model)
                    let result = try ChunkResult.parse(completion.text)
                    let problems = result.problems(for: chunk)
                    if !problems.isEmpty {
                        guard attempt < 3 else { throw PreparationError.invalidAnswer(problems.joined(separator: "; ")) }
                        message += "\n\nYour previous answer had these problems: \(problems.joined(separator: "; ")). Reply again with the complete corrected JSON."
                        continue
                    }
                    try JSONFile.write(result, to: file, compact: true)
                    results.append(result)
                    knownKeys += (result.lexicon ?? [:]).keys.filter { !knownKeys.contains($0) }
                    job?.done = results.count
                    break
                } catch is CancellationError {
                    return
                } catch {
                    if attempt < 3, !(error is AnthropicError) || (error as? AnthropicError).map(isRetryable) == true {
                        try? await Task.sleep(for: .seconds(Double(attempt) * 5))
                        continue
                    }
                    job?.state = .failed(error.localizedDescription)
                    return
                }
            }
        }
        do {
            let book = try BookAssembler.assemble(
                source: source, results: results, level: level,
                producedBy: Producer(method: "api", model: client.model.id,
                                     date: ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate]),
                                     source: source.title))
            job?.state = .finished
            onFinished?(book)
        } catch {
            job?.state = .failed(error.localizedDescription)
        }
    }

    private func isRetryable(_ error: AnthropicError) -> Bool {
        if case .http(let status, _) = error { return status == 429 || status >= 500 }
        return error == .truncated
    }

    private func cost(_ completion: Completion, model: ClaudeModel) -> Double {
        (Double(completion.inputTokens) * model.input
            + Double(completion.cacheWriteTokens) * model.input * 1.25
            + Double(completion.cacheReadTokens) * model.cacheRead
            + Double(completion.outputTokens) * model.output) / 1_000_000
    }

    enum PreparationError: LocalizedError {
        case invalidAnswer(String)
        var errorDescription: String? {
            switch self {
            case .invalidAnswer(let problems): "Invalid answer: \(problems)"
            }
        }
    }
}
