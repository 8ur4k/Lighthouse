import Foundation

/// What answers one of the guest's TCP connections (a relay to the real server, the fake internet, TLS reading…).
protocol LabFlowHandler: AnyObject {
    /// Decide whether the connection is accepted (SYN-ACK) or refused (reset), like a server would.
    func open(_ conn: TCPConn, ready: @escaping (Bool) -> Void)
    func guestData(_ b: Bytes)
    /// The guest closed its side (FIN).
    func guestClosed()
    /// The connection is gone (reset, timeout, lab stopping).
    func abort()
    /// Bytes from the guest not yet passed on (holds the guest back when the other side is slow).
    var backlog: Int { get }
}

/// The lab's end of one guest TCP connection: a small, honest TCP (in order only: the cable never loses or reorders).
final class TCPConn {
    unowned let stack: LabStack
    let key: TCPKey
    let handler: LabFlowHandler
    private enum State { case opening, synReceived, established, closed }
    private var state = State.opening
    private let guestISN: UInt32
    private var rcvNxt: UInt32
    private let iss = UInt32.random(in: 0...UInt32.max)
    private var sndUna: UInt32
    private var sndNxt: UInt32
    private let mss: Int
    private var guestWindow = 65535
    private var out = Bytes()            // from sndUna on: sent-not-acked, then not yet sent
    private var finQueued = false, finSent = false, finAcked = false, guestFin = false
    private var lastProgress = Date(), lastActivity = Date(), synAckAt = Date()
    private var lastAdvertised = 65535
    private(set) var bytesFromGuest = 0, bytesToGuest = 0
    let opened = Date()

    init(stack: LabStack, key: TCPKey, syn: TCPSegment, handler: LabFlowHandler) {
        self.stack = stack; self.key = key; self.handler = handler
        guestISN = syn.seq
        rcvNxt = syn.seq &+ 1
        sndUna = iss; sndNxt = iss
        mss = min(max(syn.mss ?? 536, 536), 1460)
    }

    func start() {
        handler.open(self) { [weak self] ok in
            guard let self else { return }
            self.stack.q.async {
                guard self.state == .opening else { return }
                if ok { self.state = .synReceived; self.sendSynAck() } else { self.refuse() }
            }
        }
    }

    private func sendSynAck() {
        sndNxt = iss &+ 1
        synAckAt = Date()
        emit(seq: iss, flags: [.syn, .ack], mss: 1460)
    }

    private func refuse() {
        emit(seq: 0, flags: [.rst, .ack])
        state = .closed
        stack.removeTCP(key)
    }

    private var ourWindow: Int { max(0, 65535 - handler.backlog) }

    private func emit(seq: UInt32, flags: TCPSegment.Flags, mss: UInt16? = nil, payload: Bytes = []) {
        let w = ourWindow
        lastAdvertised = w
        let seg = TCPSegment.build(src: key.dst, dst: stack.guestIP, srcPort: key.dstPort, dstPort: key.guestPort, seq: seq, ack: rcvNxt,
                                   flags: flags, window: UInt16(w), mss: mss, payload: payload)
        stack.sendIP(src: key.dst, dst: stack.guestIP, proto: 6, payload: seg)
    }

    private func sendAck() { emit(seq: sndNxt, flags: .ack) }

    func receive(_ t: TCPSegment) {
        lastActivity = Date()
        if t.flags.contains(.rst) { teardown(); return }
        switch state {
        case .opening, .closed: return
        case .synReceived:
            if t.flags.contains(.syn) { sendSynAck(); return }
        case .established:
            if t.flags.contains(.syn) { sendAck(); return }
        }
        if t.flags.contains(.ack) {
            if seqLT(sndUna, t.ack), seqLE(t.ack, sndNxt) {
                var acked = Int(t.ack &- sndUna)
                if state == .synReceived { acked -= 1; state = .established }
                if finSent, t.ack == sndNxt { finAcked = true; acked -= 1 }
                if acked > 0 { out.removeFirst(min(acked, out.count)); bytesToGuest += acked }
                sndUna = t.ack
                lastProgress = Date()
            } else if state == .synReceived, t.ack == sndNxt {
                state = .established
            }
            guestWindow = Int(t.window)
        }
        guard state == .established else { return }
        var needAck = false
        if !t.payload.isEmpty {
            if t.seq == rcvNxt {
                rcvNxt = rcvNxt &+ UInt32(t.payload.count)
                bytesFromGuest += t.payload.count
                handler.guestData(t.payload)
            }
            needAck = true
        }
        if t.flags.contains(.fin), t.seq &+ UInt32(t.payload.count) &+ 1 == rcvNxt &+ 1, !guestFin {
            guestFin = true
            rcvNxt = rcvNxt &+ 1
            needAck = true
            handler.guestClosed()
        }
        if needAck { sendAck() }
        pump()
        checkDone()
    }

    // MARK: to the guest

    func sendToGuest(_ b: Bytes) {
        guard state != .closed, !finQueued, !b.isEmpty else { return }
        out += b
        pump()
    }

    func finishToGuest() {
        guard state != .closed else { return }
        finQueued = true
        pump()
        checkDone()
    }

    func resetToGuest() {
        guard state != .closed else { return }
        emit(seq: sndNxt, flags: [.rst, .ack])
        state = .closed
        handler.abort()
        stack.removeTCP(key)
    }

    /// The handler passed data on: tell the guest it may send more.
    func windowOpened() {
        guard state == .established else { return }
        if ourWindow > lastAdvertised + 8192 || (lastAdvertised < mss && ourWindow >= mss) { sendAck() }
    }

    func pump() {
        guard state == .established else { return }
        while true {
            let offset = Int(sndNxt &- sndUna) - (finSent ? 1 : 0)
            let avail = out.count - offset
            guard avail > 0, !finSent else { break }
            let room = guestWindow - offset
            guard room > 0, !stack.guestBacklogged else { break }
            let n = min(mss, avail, room)
            emit(seq: sndNxt, flags: [.ack, .psh], payload: Bytes(out[offset..<offset + n]))
            sndNxt = sndNxt &+ UInt32(n)
        }
        let offset = Int(sndNxt &- sndUna) - (finSent ? 1 : 0)
        if finQueued, !finSent, offset == out.count {
            emit(seq: sndNxt, flags: [.fin, .ack])
            sndNxt = sndNxt &+ 1
            finSent = true
        }
    }

    func tick() {
        let now = Date()
        switch state {
        case .opening, .closed: return
        case .synReceived:
            if now.timeIntervalSince(synAckAt) > 1 { sendSynAck() }
            if now.timeIntervalSince(lastActivity) > 30 { teardown() }
            return
        case .established: break
        }
        if sndUna != sndNxt, now.timeIntervalSince(lastProgress) > 1 {
            // Go back to the first unacknowledged byte (nothing is lost on the cable; this only covers a full guest).
            sndNxt = sndUna
            finSent = false
            lastProgress = now
            pump()
        }
        if now.timeIntervalSince(lastActivity) > 600 { teardown() }
    }

    private func checkDone() {
        if guestFin, finAcked { state = .closed; stack.removeTCP(key); handler.abort() }
    }

    private func teardown() {
        guard state != .closed else { return }
        state = .closed
        handler.abort()
        stack.removeTCP(key)
    }

    func abort() {
        if state != .closed { emit(seq: sndNxt, flags: [.rst, .ack]) }
        state = .closed
        handler.abort()
    }
}
