import SwiftUI

/// Renders the Markdown the assistant writes: headings, lists (nested and numbered), quotes, code blocks, tables,
/// separators and inline styles. SwiftUI's own `Text(markdown:)` only understands inline styles.
struct MarkdownText: View {
    var text: String

    var body: some View {
        let blocks = MarkdownText.parse(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks.indices, id: \.self) { i in
                view(for: blocks[i], first: i == 0)
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    enum Block {
        case heading(Int, String)
        case paragraph(String)
        case item(level: Int, marker: String, text: String)
        case quote(String)
        case code(String)
        case table([[String]])
        case rule
    }

    @ViewBuilder
    private func view(for b: Block, first: Bool) -> some View {
        switch b {
        case .heading(let level, let t):
            Text(MarkdownText.inline(t))
                .font(level <= 1 ? .title3.weight(.bold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, first ? 0 : 6)
        case .paragraph(let t):
            Text(MarkdownText.inline(t)).lineSpacing(3)
        case .item(let level, let marker, let t):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(minWidth: 14, alignment: .trailing)
                Text(MarkdownText.inline(t)).lineSpacing(3)
            }
            .padding(.leading, CGFloat(level) * 18)
        case .quote(let t):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color.secondary.opacity(0.5)).frame(width: 3)
                Text(MarkdownText.inline(t)).foregroundStyle(.secondary)
            }
        case .code(let t):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(t).font(.system(.callout, design: .monospaced)).padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
        case .table(let rows):
            MarkdownTable(rows: rows)
        case .rule:
            Divider().padding(.vertical, 2)
        }
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    static func parse(_ text: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        var table: [[String]] = []
        var code: [String]?
        func flushPara() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
        }
        func flushTable() {
            if !table.isEmpty { out.append(.table(table)); table = [] }
        }
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if line.hasPrefix("```") { out.append(.code(code!.joined(separator: "\n"))); code = nil } else { code!.append(raw) }
                continue
            }
            if line.hasPrefix("```") { flushPara(); flushTable(); code = []; continue }
            if line.hasPrefix("|") {
                flushPara()
                var cells = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.first == "" { cells.removeFirst() }
                if cells.last == "" { cells.removeLast() }
                // The |---|:--:| line under the header row.
                if cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) { continue }
                table.append(cells)
                continue
            }
            flushTable()
            if line.isEmpty { flushPara(); continue }
            if line.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil { flushPara(); out.append(.rule); continue }
            if let m = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flushPara()
                let level = line[m].filter { $0 == "#" }.count
                out.append(.heading(level, String(line[m.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "# "))))
                continue
            }
            if line.hasPrefix(">") {
                flushPara()
                out.append(.quote(String(line.drop(while: { $0 == ">" || $0 == " " }))))
                continue
            }
            let indent = raw.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            if let m = line.range(of: #"^[-*+•]\s+"#, options: .regularExpression) {
                flushPara()
                out.append(.item(level: min(3, indent / 2), marker: indent >= 2 ? "◦" : "•", text: String(line[m.upperBound...])))
                continue
            }
            if let m = line.range(of: #"^\d{1,3}[.)]\s+"#, options: .regularExpression) {
                flushPara()
                let num = line[m].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ")", with: ".")
                out.append(.item(level: min(3, indent / 2), marker: num, text: String(line[m.upperBound...])))
                continue
            }
            para.append(line)
        }
        if let code { out.append(.code(code.joined(separator: "\n"))) }
        flushPara()
        flushTable()
        return out
    }
}

private struct MarkdownTable: View {
    var rows: [[String]]
    var body: some View {
        let cols = rows.map(\.count).max() ?? 0
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(0..<cols, id: \.self) { c in
                            Text(MarkdownText.inline(c < rows[r].count ? rows[r][c] : ""))
                                .font(r == 0 ? .callout.weight(.semibold) : .callout)
                                .foregroundStyle(r == 0 ? Color.secondary : Color.primary)
                        }
                    }
                    if r == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .padding(12)
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.cardStroke))
    }
}
