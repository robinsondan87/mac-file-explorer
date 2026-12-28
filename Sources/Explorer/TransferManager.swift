import AppKit

/// Each Explorer window has a single writer. Additional requests stay ordered
/// while navigation and reading continue. Different windows are independent.
@MainActor
final class TransferManager {
    @MainActor final class Job {
        let control = TransferControl()
        let title: String
        let description: String
        let path: String
        let pasteboard: Int?
        var requests: [TransferRequest]
        var visible: [(ExplorerTab, URL)]
        var preparing = true
        var started = false
        var cancelling = false
        var finished = false
        var hasRetried = false
        var errors = [String]()
        var failed = [TransferRequest]()
        var progress: TransferProgress?
        var message = "Queued"

        init(_ requests: [TransferRequest], title: String, pasteboard: Int?, owner: ExplorerController) {
            self.requests = requests
            self.title = title
            self.pasteboard = pasteboard
            visible = owner.visiblePanes.map { ($0.tab, $0.visit.folder) }
            let first = requests[0]
            description = title + "  ·  " + (requests.count == 1 ? first.source.lastPathComponent : "\(requests.count) items")
            path = requests.allSatisfy { $0.folder == first.folder } ? first.folder.path : "Multiple destinations"
        }
    }

    private weak var owner: ExplorerController?
    private var panel: TransferPanel?
    private(set) var jobs: [Job] = []
    private(set) var active: Job?
    private var automatic = false
    private var hidden = false

    var hasPending: Bool { jobs.contains { !$0.finished } }

    init(owner: ExplorerController) { self.owner = owner }

    func enqueue(_ requests: [TransferRequest], title: String, pasteboard: Int? = nil) {
        guard let owner, owner.canEnqueue, !requests.isEmpty else { return }
        if let count = pasteboard, !FileClipboard.reserveMove(count) { return }
        let job = Job(requests, title: title, pasteboard: pasteboard, owner: owner)
        jobs.append(job)
        owner.busy = true
        update()
        owner.updateClipboard()
        owner.updateUI()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self, weak job] in
            guard let self, job?.finished == false, !hidden, panel?.isVisible != true else { return }
            show(automatically: true)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let guarded = requests.map { $0.guardedForQueue() }
            DispatchQueue.main.async { [weak self] in
                guard let self, !job.finished else { return }
                job.requests = guarded
                job.preparing = false
                startNext()
            }
        }
    }

    func pause(_ job: Job) {
        guard !job.finished, !job.cancelling else { return }
        job.control.setPaused(!job.control.isPaused)
        startNext()
    }

    func cancel(_ job: Job) {
        guard !job.finished, !job.cancelling else { return }
        job.cancelling = true
        job.control.cancel()
        if !job.started {
            if let count = job.pasteboard { FileClipboard.releaseMove(count) }
            finish(job, message: "Cancelled before starting")
        } else { update() }
    }

    func retry(_ job: Job) {
        guard let owner, owner.canEnqueue, job.finished, !job.failed.isEmpty, !job.hasRetried else { return }
        let requests = job.failed
        let sameCut = requests.allSatisfy(\.move) && Set(requests.map(\.source)) == Set(FileClipboard.cutURLs)
        guard !sameCut || FileClipboard.canPaste else { return }
        job.hasRetried = true
        job.failed.removeAll()
        enqueue(requests, title: job.title, pasteboard: sameCut ? FileClipboard.pasteboard.changeCount : nil)
    }

    private func startNext() {
        defer { update() }
        guard active == nil, let owner,
              let job = jobs.first(where: { !$0.finished && !$0.control.isPaused }), !job.preparing else { return }
        active = job
        job.started = true
        job.message = "Preparing…"
        let requests = job.requests, control = job.control
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let engine = TransferEngine(control: control, resolve: { conflict in
                DispatchQueue.main.sync {
                    if let resolve = owner.resolveTransferConflict { return resolve(conflict) }
                    return TransferPanel.resolve(conflict)
                }
            }, progress: { value in
                DispatchQueue.main.async {
                    guard !job.finished else { return }
                    job.progress = value
                    self.update()
                }
            })
            let result = engine.run(requests)
            DispatchQueue.main.async { [self] in
                if let count = job.pasteboard {
                    FileClipboard.releaseMove(count)
                    FileClipboard.finishMove(count, retry: result.retry)
                }
                job.errors = result.errors
                job.failed = result.failed
                let summary = result.cancelled ? "Cancelled" : "Finished"
                let outputs = result.outputs.count == 1 ? "1 output" : "\(result.outputs.count) outputs"
                let errors = result.errors.count == 1 ? "1 error" : "\(result.errors.count) errors"
                let visible = job.visible
                finish(job, message: summary + "  ·  " + outputs + (result.errors.isEmpty ? "" : "  ·  " + errors))
                owner.transferFinished(result, title: job.title, visible: visible)
                if !result.errors.isEmpty { show() }
            }
        }
    }

    private func finish(_ job: Job, message: String) {
        job.finished = true
        job.message = message
        job.requests.removeAll()
        job.visible.removeAll()
        if active === job { active = nil }
        // Bound the in-memory session history. Never discard work in progress.
        let completed = jobs.filter(\.finished)
        if completed.count > 30, let first = completed.first(where: { $0 !== job }) {
            jobs.removeAll { $0 === first }
        }
        owner?.busy = hasPending
        if !hasPending {
            hidden = false
            if automatic { panel?.hide() }
        }
        startNext()
        owner?.updateClipboard()
        owner?.updateUI()
    }

    func clearFinished() {
        jobs.removeAll(where: \.finished)
        update()
    }

    private func update() {
        if hasPending, let owner {
            let pending = jobs.filter { !$0.finished }.count
            var text = pending == 1 ? "1 transfer" : "\(pending) transfers"
            if let active {
                if active.cancelling { text += "  ·  Cancelling…" }
                else if active.control.isPaused { text += "  ·  Paused" }
                else if let value = active.progress {
                    if value.total > 0 && !value.scanning {
                        text += "  ·  \(Int(100 * Double(value.completed) / Double(value.total)))%"
                    }
                    text += "  ·  " + value.name
                } else { text += "  ·  " + active.message }
            } else { text += jobs.allSatisfy { $0.finished || $0.control.isPaused } ? "  ·  Paused" : "  ·  Queued" }
            owner.operationStatus = text
            owner.ui.status.status.stringValue = text
        }
        if panel?.isVisible == true { panel?.update(jobs) }
    }

    func show(automatically: Bool = false) {
        if panel == nil { panel = TransferPanel(manager: self) }
        automatic = automatically
        hidden = false
        panel?.update(jobs)
        panel?.show(near: owner?.window, activate: !automatically)
    }

    func userClosedPanel() { hidden = hasPending }

    func close() {
        owner = nil
        panel?.hide()
        panel = nil
        for job in jobs where !job.finished {
            job.control.cancel()
            if !job.started, let count = job.pasteboard { FileClipboard.releaseMove(count) }
        }
    }
}
