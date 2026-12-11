import Foundation
import Darwin
import CPcap

/// Hand-assembled classic BPF programs for pktap captures. libpcap cannot compile filter expressions for the
/// pktap link type, so the kernel filter is built here: it skips the variable-length pktap header (little-endian
/// length at offset 0) and the link header (by the original DLT), then keeps only
///   • UDP from/to port 53 (DNS),
///   • TCP whose payload starts with a TLS ClientHello (0x16 … type 1),
///   • TCP to port 80 (plain HTTP requests).
/// Everything else stays in the kernel, so watching costs almost nothing even during large downloads.
enum BPFProgram {
    enum Op {
        case ins(UInt16, UInt32)
        case jeq(UInt32, String?, String?)
        case ja(String)
        case label(String)
    }

    // Opcodes
    static let ldbAbs: UInt16 = 0x30, ldbInd: UInt16 = 0x50, ldhInd: UInt16 = 0x48
    static let ldMem: UInt16 = 0x60, st: UInt16 = 0x02
    static let addK: UInt16 = 0x04, addX: UInt16 = 0x0c, andK: UInt16 = 0x54, lshK: UInt16 = 0x64, rshK: UInt16 = 0x74
    static let tax: UInt16 = 0x07, txa: UInt16 = 0x87, retK: UInt16 = 0x06

    static func assemble(_ ops: [Op]) -> [bpf_insn]? {
        var labels: [String: Int] = [:]
        var count = 0
        for op in ops {
            if case .label(let l) = op { labels[l] = count } else { count += 1 }
        }
        var out: [bpf_insn] = []
        for op in ops {
            let i = out.count
            func offset(_ l: String?) -> Int? {
                guard let l else { return 0 }
                guard let target = labels[l], target > i else { return nil }
                return target - i - 1
            }
            switch op {
            case .label:
                continue
            case .ins(let code, let k):
                out.append(bpf_insn(code: code, jt: 0, jf: 0, k: k))
            case .jeq(let k, let t, let f):
                guard let jt = offset(t), let jf = offset(f), jt <= 255, jf <= 255 else { return nil }
                out.append(bpf_insn(code: 0x15, jt: UInt8(jt), jf: UInt8(jf), k: k))
            case .ja(let l):
                guard let d = offset(l) else { return nil }
                out.append(bpf_insn(code: 0x05, jt: 0, jf: 0, k: UInt32(d)))
            }
        }
        return out
    }

    static func acceptAll(snaplen: UInt32) -> [bpf_insn] { [bpf_insn(code: retK, jt: 0, jf: 0, k: snaplen)] }

    static func normal(snaplen: UInt32) -> [bpf_insn] {
        let ops: [Op] = [
            // M0 = pktap header length (little-endian u32; < 64 KB so two bytes suffice)
            .ins(ldbAbs, 0), .ins(tax, 0), .ins(ldbAbs, 1), .ins(lshK, 8), .ins(addX, 0), .ins(st, 0),
            // link header length from pth_dlt (low byte at offset 8)
            .ins(ldbAbs, 8),
            .jeq(1, "eth", nil),
            .jeq(0, "null", nil),
            .jeq(108, "null", "raw"),
            .label("eth"), .ins(ldMem, 0), .ins(addK, 14), .ja("setip"),
            .label("null"), .ins(ldMem, 0), .ins(addK, 4), .ja("setip"),
            .label("raw"), .ins(ldMem, 0),
            .label("setip"), .ins(st, 1), .ins(tax, 0),
            .ins(ldbInd, 0), .ins(andK, 0xf0),
            .jeq(0x40, "v4", nil),
            .jeq(0x60, "v6", "reject"),
            // IPv4: protocol, then L4 = ip + IHL*4
            .label("v4"), .ins(ldbInd, 9), .ins(st, 2), .ins(ldbInd, 0), .ins(andK, 0x0f), .ins(lshK, 2), .ins(addX, 0), .ja("l4"),
            // IPv6: next header, L4 = ip + 40 (extension headers are not followed)
            .label("v6"), .ins(ldbInd, 6), .ins(st, 2), .ins(txa, 0), .ins(addK, 40),
            .label("l4"), .ins(st, 3), .ins(tax, 0), .ins(ldMem, 2),
            .jeq(17, "udp", nil),
            .jeq(6, "tcp", "reject"),
            .label("udp"), .ins(ldhInd, 0),
            .jeq(53, "accept", nil),
            .ins(ldhInd, 2),
            .jeq(53, "accept", "reject"),
            .label("tcp"), .ins(ldhInd, 2),
            .jeq(80, "accept", nil),
            .ins(ldbInd, 12), .ins(andK, 0xf0), .ins(rshK, 2), .ins(addX, 0), .ins(tax, 0),
            .ins(ldbInd, 0),
            .jeq(0x16, nil, "reject"),
            .ins(ldbInd, 5),
            .jeq(1, "accept", "reject"),
            .label("accept"), .ins(retK, snaplen),
            .label("reject"), .ins(retK, 0),
        ]
        return assemble(ops) ?? acceptAll(snaplen: snaplen)
    }

    /// Installs a program on a live handle; returns an error text on failure.
    static func install(_ p: OpaquePointer, _ insns: [bpf_insn]) -> String? {
        var copy = insns
        return copy.withUnsafeMutableBufferPointer { buf -> String? in
            var prog = bpf_program(bf_len: u_int(buf.count), bf_insns: buf.baseAddress)
            return pcap_setfilter(p, &prog) == 0 ? nil : String(cString: pcap_geterr(p))
        }
    }

    static func isValid(_ insns: [bpf_insn]) -> Bool {
        insns.withUnsafeBufferPointer { bpf_validate($0.baseAddress, Int32($0.count)) != 0 }
    }

    /// Runs the program in user space (self-test).
    static func matches(_ insns: [bpf_insn], _ packet: [UInt8]) -> Bool {
        insns.withUnsafeBufferPointer { prog in
            packet.withUnsafeBufferPointer { pkt in
                bpf_filter(prog.baseAddress, pkt.baseAddress, u_int(pkt.count), u_int(pkt.count)) != 0
            }
        }
    }
}
