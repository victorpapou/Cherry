#if PATCHES_ENABLED
import Foundation

/// Славик: синк по кнопке (только dev build). Клик — один цикл синка:
/// подключение к воркеру, бэклог pending-айтемов по WebSocket, задачи
/// создаются теми же `AgentTools`, что и MCP, мак акает; когда очередь
/// пуста, воркер отвечает `synced` — галочка, соединение рвётся. Ещё клик —
/// проверка заново. Постоянного соединения нет: айтемы, пришедшие офлайн,
/// ждут следующего клика (телеграм показывает «ждёт Yatt»).
///
/// Токен живёт в keychain:
/// `security add-generic-password -s slavik-device-token -a slavik -w <DEVICE_TOKEN>`.
@MainActor
final class SlavikBridge: NSObject {
    @MainActor static let shared = SlavikBridge()
    static let stateChanged = Notification.Name("yatt.slavik.state")

    enum State: String { case idle, syncing, done, error }

    /// Тот же воркер, что и у бота; токен тот же (DEVICE_TOKEN).
    private static let url = URL(string: "wss://slavik.place-cv-ceo.workers.dev/bridge")!
    /// Тестовый крюк (owner 2026-12-19): подменяет подключение, чтобы тесты
    /// проверяли машину состояний без сети. В продукте nil.
    nonisolated(unsafe) static var dialOverride: (() -> Void)?
    /// Столько попыток подключения — и сдаёмся до следующего клика.
    private static let maxAttempts = 5
    /// Тишина дольше этого закрывает цикл: айтем, который мак не смог
    /// создать, воркер не «акает», а synced шлёт только на пустую очередь.
    private static let quietLimit: TimeInterval = 45

    private(set) var state: State = .idle {
        didSet { if oldValue != state { NotificationCenter.default.post(name: Self.stateChanged, object: nil) } }
    }

    /// Ставит AppDelegate: то же, чем работает MCP-агент.
    var tools: AgentTools?

    /// Славик есть в любой сборке, но включается только личной настройкой
    /// (owner 2026-12-19), она переживает обновления:
    /// `defaults write com.viktor.yatt slavik.enabled -bool true`.
    static var enabled: Bool {
        enabledOverride ?? UserDefaults.standard.bool(forKey: "slavik.enabled")
    }
    nonisolated(unsafe) static var enabledOverride: Bool?

    /// Последний закончившийся синк: когда и сколько задач ушло в Yatt.
    /// Живёт в UserDefaults — поповер при ховере показывает его всегда.
    struct LastSync {
        let date: Date
        let count: Int
    }

    private(set) var lastSync: LastSync?
    /// Создано задач в текущем цикле синка.
    private var created = 0

    private var attempts = 0
    private var reconnecting = false
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var reconnector: Task<Void, Never>?
    private var quiet: Timer?
    /// Айтемы, уже созданные в этом цикле: уведомление не должно
    /// задублировать задачу, пока мак не акал.
    private var seen: Set<String> = []

    override init() {
        if let stamp = UserDefaults.standard.object(forKey: "slavik.lastSync.date") as? TimeInterval,
           let count = UserDefaults.standard.object(forKey: "slavik.lastSync.count") as? Int {
            lastSync = LastSync(date: Date(timeIntervalSince1970: stamp), count: count)
        }
    }

    /// Клик по кнопке: запустить синк (или проверку, если уже «всё перенесено»).
    /// Без личной настройки мост мёртв: никакое подключение не происходит.
    func check() {
        guard Self.enabled else { return }
        guard state != .syncing else { return }
        attempts = 0
        reconnecting = false
        seen.removeAll()
        created = 0
        state = .syncing
        armQuiet()
        dial()
    }

    private func dial() {
        guard state == .syncing else { return }
        if let hook = Self.dialOverride {
            hook()
            return
        }
        guard let token = Self.deviceToken() else {
            finish(.error)
            return
        }
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        self.session = session
        var request = URLRequest(url: Self.url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: request)
        self.task = task
        task.resume()
        receive()
    }

    /// Тестовый крюк: завершить цикл тем же путём, что и receive/error.
    func finishForTests(_ final: State) {
        finish(final)
    }

    private func finish(_ final: State) {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        reconnector?.cancel()
        reconnector = nil
        reconnecting = false
        quiet?.invalidate()
        quiet = nil
        if final == .done {
            let record = LastSync(date: Date(), count: created)
            lastSync = record
            UserDefaults.standard.set(record.date.timeIntervalSince1970, forKey: "slavik.lastSync.date")
            UserDefaults.standard.set(record.count, forKey: "slavik.lastSync.count")
        }
        state = final
    }

    private func receive() {
        task?.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.state == .syncing, self.task != nil else { return }
                switch result {
                case .success(let message):
                    self.armQuiet()
                    if case .string(let text) = message { self.handle(text) }
                    self.receive()
                case .failure:
                    self.reconnect()
                }
            }
        }
    }

    private func reconnect() {
        guard state == .syncing, !reconnecting else { return }
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        attempts += 1
        guard attempts <= Self.maxAttempts else {
            finish(.error)
            return
        }
        reconnecting = true
        let delay = min(10.0, 2.0 * pow(1.5, Double(attempts - 1)))
        reconnector = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, self.state == .syncing else { return }
            self.reconnecting = false
            self.dial()
        }
    }

    /// Тишина дольше quietLimit — цикл кончился без `synced`.
    private func armQuiet() {
        quiet?.invalidate()
        quiet = Timer.scheduledTimer(withTimeInterval: Self.quietLimit, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state == .syncing else { return }
                self.finish(.idle)
            }
        }
    }

    // MARK: - Протокол воркера

    /// Внутрь: `{"type":"item","item":{id,title,details,space_id,space_name,column_key,files}}`
    /// и `{"type":"synced"}`, когда очередь пуста.
    /// От мака: `{"type":"ack","items":[{"id":…,"task_id":…}]}`.
    private func handle(_ text: String) {
        guard
            let frame = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        else { return }
        switch frame["type"] as? String {
        case "synced":
            finish(.done)
        case "item":
            guard let item = frame["item"] as? [String: Any], let id = item["id"] as? String else { return }
            guard seen.insert(id).inserted else { return }
            let details = item["details"] as? String ?? ""
            guard !Self.videoLinks(in: details).isEmpty else {
                take(item: item, id: id, details: details)
                return
            }
            // Видео качается не на главном потоке, задача заводится после.
            let cycle = task
            Task { [weak self] in
                let (local, files) = await Self.fetchVideos(in: details)
                defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
                // Цикл кончился или переподключился: айтем придёт ещё раз.
                guard let self, self.state == .syncing, self.task === cycle else { return }
                self.armQuiet()
                self.take(item: item, id: id, details: local)
            }
        default:
            break
        }
    }

    private func take(item: [String: Any], id: String, details: String) {
        guard let taskId = make(item: item, details: details) else {
            // Не создалось: не акаем, айтем остаётся pending и придёт
            // снова при следующей проверке.
            seen.remove(id)
            return
        }
        created += 1
        send(["type": "ack", "items": [["id": id, "task_id": taskId]]])
    }

    // MARK: - Видео

    /// Воркер отдаёт видео ссылкой (`[Видео](…/f/…)`); в заметке ему место
    /// блоком. Только свои файлы и только то, что играет macOS.
    nonisolated static func videoLinks(in details: String) -> [(range: Range<String.Index>, url: URL)] {
        let link = /!?\[[^\]\n]*\]\((https:\/\/slavik\.place-cv-ceo\.workers\.dev\/f\/[^)\s]+)\)/
        return details.matches(of: link).compactMap { match in
            guard let url = URL(string: String(match.output.1)),
                  ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
            else { return nil }
            return (match.range, url)
        }
    }

    /// Ссылки на скачанные видео становятся `![](путь)`. Что не скачалось,
    /// остаётся ссылкой и не теряется.
    private nonisolated static func fetchVideos(in details: String) async -> (String, [URL]) {
        var text = details
        var files: [URL] = []
        for link in videoLinks(in: details).reversed() {
            let request = URLRequest(url: link.url, timeoutInterval: 30)
            guard let (loaded, response) = try? await URLSession.shared.download(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200
            else { continue }
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).\(link.url.pathExtension.lowercased())")
            guard (try? FileManager.default.moveItem(at: loaded, to: file)) != nil else { continue }
            files.append(file)
            text.replaceSubrange(link.range, with: "![](\(file.path))")
        }
        return (text, files)
    }

    private func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        task?.send(.data(data)) { _ in }
    }

    /// Задача теми же тулами, что и MCP: колонка — реальный ColumnId из
    /// снимка (column_key), иначе первая открытая колонка спейса с этим именем.
    private func make(item: [String: Any], details: String) -> String? {
        guard let tools else { return nil }
        let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !title.isEmpty else { return nil }
        var column = (item["column_key"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if column == nil, let space = item["space_name"] as? String {
            column = firstColumn(of: space, tools: tools)
        }
        guard let column else { return nil }
        guard let answer = try? tools.call("add_task", ["column": column, "title": title]),
              let made = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any],
              let taskId = made["id"] as? String, !taskId.isEmpty
        else { return nil }

        var note: [String] = []
        do {
            let trimmed = details.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty && trimmed != title { note.append(trimmed) }
        }
        let files = (item["files"] as? [[String: Any]]) ?? []
        if !files.isEmpty {
            note.append("📎 вложений: \(files.count) — картинки пока не переносятся")
        }
        if !note.isEmpty {
            let markdown = note.joined(separator: "\n\n")
            if (try? tools.call("append_note", ["id": taskId, "markdown": markdown])) == nil {
                // Файл не принят (не тот формат): текст всё равно в заметку.
                let plain = item["details"] as? String ?? ""
                _ = try? tools.call("append_note", ["id": taskId, "markdown": plain])
            }
        }
        return taskId
    }

    private func firstColumn(of spaceName: String, tools: AgentTools) -> String? {
        guard let raw = try? tools.call("list_spaces", [:]),
              let spaces = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [[String: Any]]
        else { return nil }
        let space = spaces.first { ($0["name"] as? String) == spaceName }
        let columns = (space?["columns"] as? [[String: Any]]) ?? []
        let open = columns.first { ($0["done_column"] as? Bool) != true }
        return (open?["id"] as? String) ?? columns.first?["id"] as? String
    }

    // MARK: - Keychain

    private nonisolated static func deviceToken() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "slavik-device-token", "-w"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : token
        } catch {
            return nil
        }
    }
}

extension SlavikBridge: URLSessionWebSocketDelegate {
    nonisolated func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
    ) {
        Task { @MainActor in
            guard self.state == .syncing, webSocketTask === self.task else { return }
            self.attempts = 0
        }
    }

    nonisolated func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        Task { @MainActor in
            guard self.state == .syncing, webSocketTask === self.task else { return }
            self.reconnect()
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil else { return }
        Task { @MainActor in
            guard self.state == .syncing, task === self.task else { return }
            self.reconnect()
        }
    }
}
#endif
