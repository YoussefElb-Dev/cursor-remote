import SwiftUI
import UIKit

private enum MarkdownBlock: Identifiable {
    case text(id: Int, content: String)
    case code(id: Int, language: String, code: String)

    var id: Int {
        switch self {
        case .text(let id, _), .code(let id, _, _): return id
        }
    }
}

struct MarkdownRendererView: View {
    let markdown: String
    let accentColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(parseBlocks(markdown)) { block in
                switch block {
                case .text(_, let text):
                    if let attributed = try? AttributedString(markdown: text, options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                        Text(attributed)
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .tint(accentColor)
                            .textSelection(.enabled)
                            .lineSpacing(4)
                    } else {
                        Text(text)
                            .font(.system(size: 15))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .textSelection(.enabled)
                    }
                case .code(_, let language, let code):
                    CodeBlockView(language: language, code: code, accentColor: accentColor)
                }
            }
        }
    }

    private func parseBlocks(_ input: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let lines = input.components(separatedBy: "\n")
        var inCode = false
        var currentLang = ""
        var buffer: [String] = []
        var nextId = 0

        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    blocks.append(.code(id: nextId, language: currentLang, code: buffer.joined(separator: "\n")))
                    nextId += 1
                    buffer = []
                    currentLang = ""
                    inCode = false
                } else {
                    if !buffer.isEmpty {
                        blocks.append(.text(id: nextId, content: buffer.joined(separator: "\n")))
                        nextId += 1
                        buffer = []
                    }
                    currentLang = line.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces)
                    inCode = true
                }
            } else {
                buffer.append(line)
            }
        }
        if !buffer.isEmpty {
            if inCode {
                blocks.append(.code(id: nextId, language: currentLang, code: buffer.joined(separator: "\n")))
            } else {
                blocks.append(.text(id: nextId, content: buffer.joined(separator: "\n")))
            }
        }
        return blocks
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String
    let accentColor: Color
    @State private var copied = false
    @State private var wrapLines = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language.lowercased())
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OLEDTheme.textSecondary)
                Spacer()
                Button {
                    wrapLines.toggle()
                } label: {
                    Image(systemName: wrapLines ? "text.alignleft" : "arrow.left.and.right")
                        .font(.system(size: 11))
                        .foregroundStyle(OLEDTheme.textSecondary)
                }
                .padding(.trailing, 8)
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(copied ? "Copied" : "Copy")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(copied ? accentColor : OLEDTheme.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(OLEDTheme.surfaceElevated)

            Group {
                if wrapLines {
                    codeLinesView
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        codeLinesView
                    }
                }
            }
            .padding(12)
        }
        .background(OLEDTheme.pitchBlack)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(OLEDTheme.hairline, lineWidth: 1)
        )
    }

    private var codeLinesView: some View {
        let lines = code.components(separatedBy: "\n")
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(idx + 1)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OLEDTheme.textMuted)
                        .frame(minWidth: 20, alignment: .trailing)
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(line.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? OLEDTheme.textMuted : OLEDTheme.textPrimary)
                        .fixedSize(horizontal: !wrapLines, vertical: true)
                }
            }
        }
    }
}
