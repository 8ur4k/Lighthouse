import Foundation
import SwiftUI
import AppKit

struct ApprovalOption: Identifiable, Hashable, Sendable {
    enum Role: Sendable { case primary, destructive, cancel, normal }
    var id: String
    var title: String
    var role: Role = .normal
}

enum ApprovalResult: Sendable, Equatable {
    case approved(note: String?)
    case denied(note: String?)
    case answered(option: String?, text: String?)

    var isApproved: Bool { if case .approved = self { return true }; return false }
    var note: String? {
        switch self {
        case .approved(let n), .denied(let n): return n
        case .answered(_, let t): return t
        }
    }
}

@MainActor
@Observable
final class ApprovalRequest: Identifiable {
    let id = UUID()
    let agent: String
    let title: String
    let detail: String
    let risk: Int            // 0 low, 1 medium, 2 high
    let symbol: String
    let options: [ApprovalOption]
    let allowsText: Bool
    let isQuestion: Bool
    let created = Date()
    var text = ""
    @ObservationIgnored var continuation: CheckedContinuation<ApprovalResult, Never>?

    init(agent: String, title: String, detail: String, risk: Int, symbol: String, options: [ApprovalOption], allowsText: Bool, isQuestion: Bool) {
        self.agent = agent
        self.title = title
        self.detail = detail
        self.risk = risk
        self.symbol = symbol
        self.options = options
        self.allowsText = allowsText
        self.isQuestion = isQuestion
    }
}

struct AgentStep: Identifiable, Sendable {
    enum Status: Sendable { case running, done, failed, waiting, denied }
    let id = UUID()
    var time = Date()
    var title: String
    var detail: String?
    var status: Status
    var tool: String
}

@MainActor
@Observable
final class AgentSession: Identifiable {
    enum Kind: Sendable { case mcp, deepseek }
    let id = UUID()
    var name: String
    let kind: Kind
    let started = Date()
    var lastActivity = Date()
    var steps: [AgentStep] = []
    var inFlight = 0
    var connected = true

    init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }

    func begin(_ title: String, tool: String, detail: String? = nil) -> UUID {
        lastActivity = Date()
        inFlight += 1
        let s = AgentStep(title: title, detail: detail, status: .running, tool: tool)
        steps.append(s)
        if steps.count > 200 { steps.removeFirst(steps.count - 200) }
        return s.id
    }

    func finish(_ id: UUID, status: AgentStep.Status, detail: String? = nil) {
        lastActivity = Date()
        inFlight = max(0, inFlight - 1)
        if let i = steps.firstIndex(where: { $0.id == id }) {
            steps[i].status = status
            if let detail { steps[i].detail = detail }
        }
    }

    func setStatus(_ id: UUID, _ status: AgentStep.Status) {
        if let i = steps.firstIndex(where: { $0.id == id }) { steps[i].status = status }
    }

    func note(_ text: String) {
        lastActivity = Date()
        steps.append(AgentStep(title: text, detail: nil, status: .done, tool: "note"))
    }
}

@MainActor
@Observable
final class AgentCenter {
    var sessions: [AgentSession] = []
    var approvals: [ApprovalRequest] = []
    var highlightTarget: String?
    var glowing = false
    var panelExpanded = true
    @ObservationIgnored var aiBusy: () -> Bool = { false }
    @ObservationIgnored var onLog: ((String, String, String?) -> Void)?   // actor, title, detail
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var highlightClear: DispatchWorkItem?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let now = Date()
        let active = !approvals.isEmpty || aiBusy() || sessions.contains { $0.inFlight > 0 || now.timeIntervalSince($0.lastActivity) < 3.5 }
        if active != glowing { withAnimation(.easeInOut(duration: 0.6)) { glowing = active } }
        // Forget idle, disconnected sessions after a while. Only write when something goes: every write to an
        // observed property redraws the views that read it, and this runs twice a second.
        let stale: (AgentSession) -> Bool = { !$0.connected && now.timeIntervalSince($0.lastActivity) > 600 }
        if sessions.contains(where: stale) { sessions.removeAll(where: stale) }
    }

    /// Only outside (MCP) agents get the floating panel, and only while they are working: the built-in assistant
    /// shows its steps inside the chat.
    var visibleSessions: [AgentSession] {
        sessions.filter { $0.kind == .mcp && $0.inFlight > 0 }
    }

    /// Approval cards that float over the window (outside agents). The built-in assistant's cards live in its chat.
    var floatingApprovals: [ApprovalRequest] { approvals.filter { $0.agent != AssistantModel.agentName } }
    var assistantApprovals: [ApprovalRequest] { approvals.filter { $0.agent == AssistantModel.agentName } }

    func openSession(name: String, kind: AgentSession.Kind) -> AgentSession {
        let s = AgentSession(name: name, kind: kind)
        sessions.append(s)
        return s
    }

    func closeSession(_ s: AgentSession) {
        s.connected = false
        // Any approval still waiting from this agent is answered "denied" so nothing hangs.
        for a in approvals where a.agent == s.name { resolve(a, .denied(note: String(localized: "Connection closed"))) }
    }

    /// Shows an in-app approval card and suspends until the user answers.
    func requestApproval(agent: String, title: String, detail: String, risk: Int, symbol: String = "hand.raised.fill",
                         options: [ApprovalOption]? = nil, allowsText: Bool = true, isQuestion: Bool = false) async -> ApprovalResult {
        let opts = options ?? [ApprovalOption(id: "approve", title: String(localized: "Approve"), role: risk >= 2 ? .destructive : .primary),
                               ApprovalOption(id: "deny", title: String(localized: "Deny"), role: .cancel)]
        let req = ApprovalRequest(agent: agent, title: title, detail: detail, risk: risk, symbol: symbol, options: opts, allowsText: allowsText, isQuestion: isQuestion)
        return await withCheckedContinuation { cont in
            req.continuation = cont
            withAnimation(.spring(duration: 0.4)) { approvals.append(req) }
            if !NSApp.isActive {
                NSApp.requestUserAttention(.informationalRequest)
                Notifier.shared.send(id: "approval-\(req.id)", title: String(localized: "\(agent) is waiting for your approval"), body: title, cooldown: 0, sound: true)
            }
        }
    }

    func resolve(_ req: ApprovalRequest, _ result: ApprovalResult) {
        guard let c = req.continuation else { return }
        req.continuation = nil
        withAnimation(.spring(duration: 0.35)) { approvals.removeAll { $0.id == req.id } }
        c.resume(returning: result)
        let verdict: String
        switch result {
        case .approved: verdict = String(localized: "approved")
        case .denied: verdict = String(localized: "denied")
        case .answered(let o, let t): verdict = String(localized: "answered: ") + (t?.isEmpty == false ? t! : (req.options.first { $0.id == o }?.title ?? o ?? ""))
        }
        onLog?(req.agent, "\(req.title) — \(verdict)", req.isQuestion ? nil : req.detail)
    }

    func choose(_ req: ApprovalRequest, option: ApprovalOption) {
        let text = req.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if req.isQuestion {
            resolve(req, .answered(option: option.id, text: text.isEmpty ? nil : text))
            return
        }
        switch option.role {
        case .cancel: resolve(req, .denied(note: text.isEmpty ? nil : text))
        case .primary, .destructive: resolve(req, .approved(note: text.isEmpty ? nil : text))
        case .normal: resolve(req, .answered(option: option.id, text: text.isEmpty ? nil : text))
        }
    }

    func sendText(_ req: ApprovalRequest) {
        let text = req.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        resolve(req, .answered(option: nil, text: text))
    }

    func highlight(_ target: String) {
        withAnimation { highlightTarget = target }
        highlightClear?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { withAnimation { self?.highlightTarget = nil } } }
        highlightClear = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }
}
