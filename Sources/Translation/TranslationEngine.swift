import Foundation

public actor TranslationEngine {
    private struct Job {
        let id: UUID
        let request: ChatRequest
        let testKey: String?
        let refresh: Bool
        let continuation: CheckedContinuation<TranslationResult, Error>

        var priority: Bool { testKey != nil || request.task.writing }
    }

    private let fetch: ChatService.Fetch
    private let lookup: ChatService.Lookup
    private var pending: [Job] = []
    private var running: [UUID: (request: ChatRequest, task: Task<Void, Never>)] = [:]
    private var rateLimitedUntil: [ModelProfile: Date] = [:]
    private var cache: [(request: ChatRequest, result: TranslationResult)] = []

    public init() {
        fetch = { try await ChatService.fetch($0) }
        lookup = { try KeyVault.read(for: $0) }
    }

    init(fetch: @escaping ChatService.Fetch, lookup: @escaping ChatService.Lookup) {
        self.fetch = fetch
        self.lookup = lookup
    }

    public func run(
        _ task: TranslationTask, text: String, profile: ModelProfile,
        refresh: Bool = false
    ) async throws -> TranslationResult {
        try await submit(ChatRequest(task: task, text: text, profile: profile), refresh: refresh)
    }

    public func test(profile: ModelProfile, key: String) async throws -> TranslationResult {
        try await submit(
            ChatRequest(task: .read, text: "I need a hint.", profile: profile),
            refresh: true, testKey: key)
    }

    public func cancelAll() {
        for job in pending { job.continuation.resume(throwing: CancellationError()) }
        pending.removeAll()
        for item in running.values { item.task.cancel() }
    }

    private func cancel(_ id: UUID) {
        if let i = pending.firstIndex(where: { $0.id == id }) {
            pending.remove(at: i).continuation.resume(throwing: CancellationError())
        }
        running[id]?.task.cancel()
    }

    private func submit(_ request: ChatRequest, refresh: Bool, testKey: String? = nil) async throws -> TranslationResult
    {
        try Task.checkCancellation()
        guard !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationError.empty
        }
        guard !TextSafety.isSensitive(request.task.input(request.text)) else { throw TranslationError.sensitive }
        if !refresh, let result = cached(request) { return result }
        let id = UUID()
        let result: TranslationResult = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let job = Job(id: id, request: request, testKey: testKey, refresh: refresh, continuation: continuation)
                if job.priority, let first = pending.firstIndex(where: { !$0.priority }) {
                    pending.insert(job, at: first)
                } else {
                    pending.append(job)
                }
                schedule()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        try Task.checkCancellation()
        return result
    }

    private func cached(_ request: ChatRequest) -> TranslationResult? {
        guard let index = cache.firstIndex(where: { $0.request == request }) else { return nil }
        let item = cache.remove(at: index)
        cache.append(item)
        return item.result.reused()
    }

    private func schedule() {
        // Equivalent jobs wait for the first result and share its cache entry.
        while running.count < 2,
            let index = pending.firstIndex(where: { job in
                !running.values.contains(where: { $0.request == job.request })
            })
        {
            let job = pending.remove(at: index)
            if !job.refresh, let result = cached(job.request) {
                job.continuation.resume(returning: result)
                continue
            }
            if let until = rateLimitedUntil[job.request.profile], until > Date() {
                job.continuation.resume(throwing: TranslationError.rateLimited)
                continue
            }
            running[job.id] = (job.request, Task { await self.perform(job) })
        }
    }

    private func perform(_ job: Job) async {
        defer {
            running.removeValue(forKey: job.id)
            schedule()
        }
        do {
            let value = try await ChatService.translate(job.request, testKey: job.testKey, lookup: lookup, fetch: fetch)
            try Task.checkCancellation()
            if job.testKey == nil && value.valid {
                cache.removeAll { $0.request == job.request }
                cache.append((job.request, value))
                if cache.count > 200 { cache.removeFirst() }
            }
            job.continuation.resume(returning: value)
        } catch {
            if error as? TranslationError == .rateLimited {
                let now = Date()
                rateLimitedUntil = rateLimitedUntil.filter { $0.value > now }
                rateLimitedUntil[job.request.profile] = now.addingTimeInterval(30)
            }
            job.continuation.resume(throwing: Task.isCancelled ? CancellationError() : error)
        }
    }
}
