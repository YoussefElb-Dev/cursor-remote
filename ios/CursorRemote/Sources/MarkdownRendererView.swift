import SwiftUI
import UIKit

struct MarkdownSegment: Identifiable {
    let id = UUID()
    let isCode: Bool
    let language: String
    let content: String
}

struct MarkdownRendererView: View {
    let markdown: String
    let accentColor: Color
    @State private var copiedId: UUID?

    private var segments: [MarkdownSegment] {
        var result: [MarkdownSegment] = []
        let lines = markdown.components(separatedBy: "\n")
        var inCode = false
        var currentLang = ""
        var buffer: [String] = []

        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    result.append(MarkdownSegment(isCode: true, language: currentLang, content: buffer.joined(separator: "\n")))
                    buffer = []
                    currentLang = ""
                    inCode = false
                } else {
                    if !buffer.isEmpty {
                        result.append(MarkdownSegment(isCode: false, language: "", content: buffer.joined(separator: "\n")))
                        buffer = []
                    }
                    currentLang = String(line.trimmingCharacters(in: .whitespaces).dropFirst(3))
                    inCode = true
                }
            } else {
                buffer.append(line)
            }
        }
        if !buffer.isEmpty {
            result.append(MarkdownSegment(isCode: inCode, language: currentLang, content: buffer.joined(separator: "\n")))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(segments) { segment in
                if segment.isCode {
                    codeBlockView(segment)
                } else {
                    proseView(segment.content)
                }
            }
        }
    }

    @ViewBuilder
    private func proseView(_ text: String) -> some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if let attributed = try? AttributedString(markdown: trimmed, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                Text(attributed)
                    .font(.system(size: 15.5))
                    .foregroundStyle(OLEDTheme.textPrimary)
                    .lineSpacing(4.5)
                    .tint(accentColor)
                    .textSelection(.enabled)
            } else {
                Text(trimmed)
                    .font(.system(size: 15.5))
                    .foregroundStyle(OLEDTheme.textPrimary)
                    .lineSpacing(4.5)
                    .textSelection(.enabled)
            }
        }
    }

    private func codeBlockView(_ segment: MarkdownSegment) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(segment.language.isEmpty ? "code" : segment.language.lowercased())
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(OLEDTheme.textSecondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = segment.content
                    copiedId = segment.id
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if copiedId == segment.id { copiedId = nil }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedId == segment.id ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                        Text(copiedId == segment.id ? "Copied" : "Copy")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(copiedId == segment.id ? accentColor : OLEDTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(OLEDTheme.surfaceElevated)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(segment.content)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Color(red: 224 / 255, green: 232 / 255, blue: 245 / 255))
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .padding(13)
            }
        }
        .background(OLEDTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(OLEDTheme.subtleStroke, lineWidth: 0.9)
        )
    }
}
