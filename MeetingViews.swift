// Pieces of the meeting page: the summary as cards, the speaker timeline under the playback
// controls, and a layout that wraps the header's chips onto more lines when the window is narrow.

import AppKit
import SwiftUI

// MARK: - Chips layout

/// Lays its children out left to right, wrapping onto a new line when the width runs out.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.items.isEmpty {
                rows.append(current)
                current = ([index], size.width, size.height)
            } else {
                current = (current.items + [index], needed, max(current.height, size.height))
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Speaker timeline

struct SpeakerSegment {
    let start: Double
    let end: Double
    let speaker: String
    let color: Color
}

struct TimelinePin: Identifiable {
    let id = UUID()
    let time: Double
    let symbol: String
    let color: Color
    let label: String
}

/// The call end to end: who was talking (a colour per speaker), bookmarks and action items as
/// pins, and where playback is. Click anywhere to go there; click a pin to play from it.
struct SpeakerTimeline: View {
    let segments: [SpeakerSegment]
    let pins: [TimelinePin]
    let duration: Double
    let time: Double
    let seek: (Double) -> Void
    let play: (Double) -> Void
    @State private var hover: Double?

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let scale = width / max(duration, 1)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 8)
                    .offset(y: 9)
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    Rectangle()
                        .fill(segment.color.opacity(0.75))
                        .frame(width: max(1, (min(segment.end, duration) - segment.start) * scale), height: 8)
                        .offset(x: segment.start * scale, y: 9)
                }
                ForEach(pins) { pin in
                    Image(systemName: pin.symbol)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(pin.color)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).frame(width: 10, height: 10))
                        .offset(x: min(max(0, pin.time * scale - 4), width - 8), y: 0)
                        .help("\(clockString(pin.time)) · \(pin.label)")
                        .onTapGesture { play(pin.time) }
                }
                Rectangle()
                    .fill(Color.primary)
                    .frame(width: 2, height: 14)
                    .offset(x: min(max(0, time * scale - 1), width - 2), y: 6)
            }
            .frame(width: width, height: 20, alignment: .topLeading)
            // Drawn over the content above, so it never changes the strip's height (which made
            // the page jump while hovering).
            .overlay(alignment: .topLeading) {
                if let hover {
                    Text(clockString(hover) + speakerAt(hover).map { " · \($0)" }.orEmpty)
                        .font(.ui(.caption2))
                        .monospacedDigit()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(.regularMaterial))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.12)))
                        .fixedSize()
                        .offset(x: min(max(0, hover * scale - 30), max(0, width - 140)), y: -18)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                seek(min(max(0, value.location.x / scale), duration))
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover = min(max(0, point.x / scale), duration)
                case .ended: hover = nil
                }
            }
        }
        .frame(height: 20)
        .accessibilityLabel("Who was speaking when")
    }

    private func speakerAt(_ t: Double) -> String? {
        segments.last { $0.start <= t }?.speaker
    }
}

extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}

// MARK: - Summary cards

struct SummarySection: Identifiable {
    let id: Int
    let title: String
    let lines: [String]

    /// Nothing but "None." (no decisions, no open questions).
    var isEmpty: Bool {
        lines.allSatisfy { line in
            let t = line.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: #"^[*\-•]\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "*", with: "")
                .lowercased()
            return t.isEmpty || t.hasPrefix("none") || t.hasPrefix("n/a") || t.hasPrefix("no ") && t.count < 60
        }
    }

    var symbol: String {
        let t = title.lowercased()
        if t.contains("summary") || t.contains("overview") { return "text.alignleft" }
        if t.contains("decision") { return "checkmark.seal" }
        if t.contains("question") { return "questionmark.circle" }
        if t.contains("action") || t.contains("to-do") || t.contains("todo") { return "checklist" }
        if t.contains("next") { return "arrow.right.circle" }
        if t.contains("risk") || t.contains("issue") || t.contains("blocker") { return "exclamationmark.triangle" }
        if t.contains("point") || t.contains("highlight") || t.contains("discuss") { return "list.bullet" }
        if t.contains("attend") || t.contains("people") || t.contains("participant") { return "person.2" }
        if t.contains("date") || t.contains("deadline") || t.contains("timeline") { return "calendar" }
        return "doc.text"
    }

    /// The tasks a summary lists under its action items, as plain text.
    static func tasks(_ markdown: String) -> [String] {
        parse(markdown).filter { $0.symbol == "checklist" && !$0.isEmpty }.flatMap(\.lines).compactMap { line in
            guard let bullet = line.range(of: #"^\s*([*\-•]|\d+[.)])\s+(\[[ xX]\]\s+)?"#, options: .regularExpression) else { return nil }
            let text = line[bullet.upperBound...].replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            return text.isEmpty || text.lowercased().hasPrefix("none") ? nil : text
        }
    }

    /// The "## Heading" sections of a summary; text before the first heading is its own section.
    static func parse(_ markdown: String) -> [SummarySection] {
        var sections: [SummarySection] = []
        var title = "Summary"
        var lines: [String] = []
        func flush() {
            if lines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                sections.append(SummarySection(id: sections.count, title: title, lines: lines))
            }
            lines = []
        }
        for raw in markdown.components(separatedBy: .newlines) {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("# ") { continue }  // "# Meeting Summary"
            if t.hasPrefix("## ") {
                flush()
                title = String(t.dropFirst(3)).replacingOccurrences(of: "**", with: "")
                continue
            }
            lines.append(raw)
        }
        flush()
        return sections
    }
}

/// The summary as cards: the overview across the top, the other sections (key points,
/// decisions, open questions…) in as many columns as fit, and the chapters at the bottom.
struct SummaryCards: View {
    let markdown: String
    let chapters: [ChapterItem]
    let query: String
    /// The action items are in the column beside the cards.
    let hideActionItems: Bool
    let openChapter: (Double) -> Void

    var body: some View {
        let all = SummarySection.parse(markdown)
        let shown = all.filter { !$0.isEmpty && !(hideActionItems && $0.symbol == "checklist") }
        let lead = shown.first { $0.symbol == "text.alignleft" } ?? shown.first
        let rest = shown.filter { $0.id != lead?.id }
        let empty = all.filter(\.isEmpty).map { $0.title.lowercased() }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let lead { card(lead, prominent: true) }
                if rest.count == 1 {
                    card(rest[0], prominent: false)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)],
                              alignment: .leading, spacing: 14) {
                        ForEach(rest) { card($0, prominent: false) }
                    }
                }
                if !empty.isEmpty {
                    Text("No \(ListFormatter.localizedString(byJoining: empty)) in this meeting.")
                        .font(.ui(.caption))
                        .foregroundColor(.secondary)
                }
                if !chapters.isEmpty { chaptersCard }
            }
            .padding(16)
        }
    }

    private func card(_ section: SummarySection, prominent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(section.title, systemImage: section.symbol)
                .font(.ui(.headline))
                .foregroundColor(prominent ? .primary : .primary.opacity(0.9))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                    lineView(line)
                }
            }
            .font(prominent ? .ui(.body) : .ui(.callout))
            .textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
            .fill(prominent ? Theme.accentSoft : Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
            .strokeBorder(prominent ? Theme.accent.opacity(0.25) : Theme.line))
    }

    @ViewBuilder private func lineView(_ raw: String) -> some View {
        let t = raw.trimmingCharacters(in: .whitespaces)
        let level = CGFloat(raw.prefix { $0 == " " }.count / 2)
        if t.isEmpty {
            EmptyView()
        } else if t.hasPrefix("### ") {
            Text(inline(String(t.dropFirst(4)))).fontWeight(.semibold).padding(.top, 2)
        } else if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("• ") {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•").foregroundColor(.secondary)
                Text(inline(t.dropFirst(2).trimmingCharacters(in: .whitespaces)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, level * 16)
        } else if let m = t.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(t[m].trimmingCharacters(in: .whitespaces)).monospacedDigit().foregroundColor(.secondary)
                Text(inline(String(t[m.upperBound...]))).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, level * 16)
        } else {
            Text(inline(t)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var chaptersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Chapters", systemImage: "list.bullet.indent").font(.ui(.headline))
            ForEach(chapters) { chapter in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Button(clockString(chapter.start)) { openChapter(chapter.start) }
                        .buttonStyle(.link)
                        .monospacedDigit()
                        .frame(width: 52, alignment: .leading)
                        .help("Show in the transcript")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(inline(chapter.title)).fontWeight(.medium)
                        if !chapter.gist.isEmpty {
                            Text(inline(chapter.gist)).foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.ui(.callout))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
    }

    /// Bold, italics, code and links from one line of Markdown, with search words marked.
    private func inline(_ s: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var out = (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
        let plain = String(out.characters)
        for word in query.split(separator: " ") where word.count > 1 {
            var from = plain.startIndex
            while let r = plain.range(of: word, options: .caseInsensitive, range: from..<plain.endIndex) {
                let start = plain.distance(from: plain.startIndex, to: r.lowerBound)
                let length = plain.distance(from: r.lowerBound, to: r.upperBound)
                let a = out.characters.index(out.startIndex, offsetBy: start)
                let b = out.characters.index(a, offsetBy: length)
                out[a..<b].backgroundColor = Color.yellow.opacity(0.45)
                from = r.upperBound
            }
        }
        return out
    }
}
