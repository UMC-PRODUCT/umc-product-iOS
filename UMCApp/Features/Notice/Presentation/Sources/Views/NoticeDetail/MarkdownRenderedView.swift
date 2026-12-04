//
//  MarkdownRenderedView.swift
//  NoticePresentation
//
//  Created by 이예지 on 6/1/26.
//

import SwiftUI
import UIKit

/// 마크다운 문자열을 서식이 적용된 상태로 표시하는 read-only 뷰입니다.
public struct MarkdownRenderedView: View {

    public let markdown: String

    public var body: some View {
        _MarkdownTextViewRepresentable(markdown: markdown)
    }
}

// MARK: - UIViewRepresentable

private struct _MarkdownTextViewRepresentable: UIViewRepresentable {

    let markdown: String

    func makeUIView(context: Context) -> BlockquoteTextView {
        let textView = BlockquoteTextView()
        textView.isEditable = false
        textView.isSelectable = true   // 링크 탭 인터랙션을 위해 selectable 유지
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.dataDetectorTypes = [.link]
        return textView
    }

    func updateUIView(_ uiView: BlockquoteTextView, context: Context) {
        guard context.coordinator.lastMarkdown != markdown else { return }
        context.coordinator.lastMarkdown = markdown

        let baseFont = UIFont(name: "Pretendard-Regular", size: 16) ?? UIFont.preferredFont(forTextStyle: .body)

        let attributed: NSAttributedString
        if MarkdownSerializer.looksLikeHTML(markdown) {
            attributed = Self.attributedStringFromHTML(markdown, baseFont: baseFont)
        } else {
            let preprocessed = MarkdownSerializer.unescapeForDisplay(markdown)
            attributed = MarkdownSerializer.deserializeForDisplay(preprocessed, baseFont: baseFont)
        }

        let mutable = NSMutableAttributedString(attributedString: attributed)
        let fullRange = NSRange(location: 0, length: mutable.length)
        mutable.enumerateAttribute(.font, in: fullRange) { value, range, _ in
            if value == nil {
                mutable.addAttribute(.font, value: baseFont, range: range)
            }
        }
        mutable.enumerateAttribute(.foregroundColor, in: fullRange) { value, range, _ in
            if value == nil {
                mutable.addAttribute(.foregroundColor, value: UIColor.label, range: range)
            }
        }

        uiView.attributedText = mutable
        uiView.setNeedsBlockquoteRefresh()
    }

    /// HTML 문자열을 서식이 적용된 NSAttributedString으로 변환합니다.
    private static func attributedStringFromHTML(
        _ html: String,
        baseFont: UIFont
    ) -> NSAttributedString {
        let css = """
            <style>
              body {
                font-family: '\(baseFont.familyName)', '-apple-system', sans-serif;
                font-size: \(Int(baseFont.pointSize))px;
              }
            </style>
            """
        let wrapped = "<html><head><meta charset='utf-8'>\(css)</head><body>\(html)</body></html>"
        guard let data = wrapped.data(using: .utf8),
              let result = try? NSAttributedString(
                  data: data,
                  options: [
                      .documentType: NSAttributedString.DocumentType.html,
                      .characterEncoding: String.Encoding.utf8.rawValue
                  ],
                  documentAttributes: nil
              ) else {
            return NSAttributedString(string: html)
        }
        return result
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: BlockquoteTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        // textContainer를 직접 바꿔 재면 안 됩니다. 첫 layoutManager 접근에서 TextKit 1로 전환되며
        // 폭이 초기화되고, 이후에는 컨테이너 높이가 현재 프레임에 묶여 본문이 잘립니다.
        let fittingSize = uiView.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        return CGSize(width: width, height: max(ceil(fittingSize.height), 1))
    }

    final class Coordinator {
        var lastMarkdown: String?
    }
}
