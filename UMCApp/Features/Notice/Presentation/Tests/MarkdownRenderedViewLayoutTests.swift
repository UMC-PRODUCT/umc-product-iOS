//
//  MarkdownRenderedViewLayoutTests.swift
//  NoticePresentationTests
//
//  Created by euijjang97 on 12/3/26.
//

import SwiftUI
import Testing
import UIKit
@testable import NoticePresentation

/// 공지 상세 본문의 높이와 인용 막대 위치를 별도 TextKit 스택으로 계산한 값과 비교한다.
@Suite("Notice markdown body layout")
@MainActor
struct MarkdownRenderedViewLayoutTests {

    // MARK: - Property

    private static let paragraph = "화면 폭에 따라 여러 줄로 줄바꿈되도록 일부러 길게 쓴 문단입니다. "
        + "문단 하나가 두 줄 이상이어야 높이 계산이 맞는지 확인할 수 있습니다."

    private static let plainMarkdown = Array(repeating: paragraph, count: 6)
        .joined(separator: "\n")

    private static let quoteMarkdown = [
        paragraph, paragraph, "> " + paragraph, "> " + paragraph, paragraph, paragraph
    ].joined(separator: "\n")

    private static let englishParagraph = "This English paragraph is long enough to wrap "
        + "onto several lines, so the editor has to measure the wrapped height."

    private static let englishQuoteMarkdown = [
        englishParagraph, englishParagraph, "> " + englishParagraph, "> Quote two",
        englishParagraph
    ].joined(separator: "\n")

    // MARK: - Function

    @Test("줄바꿈되는 문단이 있어도 본문 전체 높이를 차지한다", arguments: [
        plainMarkdown, quoteMarkdown
    ])
    func heightFitsWrappedParagraphs(markdown: String) throws {
        let screen = Screen(markdown: markdown, width: 370)
        let textView = try screen.textView()

        #expect(abs(textView.bounds.height - Reference(textView).height) <= 1)
    }

    @Test("짧은 본문이 긴 본문으로 바뀌면 높이가 늘어난다", arguments: [
        plainMarkdown, quoteMarkdown
    ])
    func heightGrowsWhenContentIsReplaced(markdown: String) throws {
        let screen = Screen(markdown: "목록에서 넘어온 짧은 본문", width: 370)
        screen.update(markdown: markdown)
        let textView = try screen.textView()

        #expect(abs(textView.bounds.height - Reference(textView).height) <= 1)
    }

    @Test("인용 막대는 첫 화면에서 인용 문단 높이에만 그려진다")
    func blockquoteBarMatchesQuoteOnFirstLayout() throws {
        let screen = Screen(markdown: Self.quoteMarkdown, width: 370)

        try expectBarMatchesQuote(in: screen.textView())
    }

    @Test("폭이 바뀌면 인용 막대와 높이가 새 줄바꿈을 따른다", arguments: [
        (CGFloat(370), CGFloat(800)), (CGFloat(800), CGFloat(370))
    ])
    func blockquoteBarFollowsWidthChange(from initial: CGFloat, to resized: CGFloat) throws {
        let screen = Screen(markdown: Self.quoteMarkdown, width: initial)
        screen.resize(width: resized)
        let textView = try screen.textView()

        #expect(abs(textView.bounds.width - resized) <= 1)
        #expect(abs(textView.bounds.height - Reference(textView).height) <= 1)
        try expectBarMatchesQuote(in: textView)
    }

    /// 영문 본문은 글꼴 대체가 없어 `updateUIView`가 본문을 다시 넣지 않는다.
    @Test("공지 수정 화면에 들어가면 입력 전에도 본문 전체와 인용 막대가 보인다", arguments: [
        quoteMarkdown, "First line\n> Quote one\n> Quote two\nLast line", englishQuoteMarkdown
    ])
    func editorShowsBlockquoteBarBeforeEditing(markdown: String) throws {
        let content = MarkdownSerializer.deserialize(
            markdown, baseFont: .systemFont(ofSize: 16)
        )
        let screen = Screen(width: 370, content: AnyView(ScrollView {
            NoticeRichTextView(
                toolbarViewModel: EditorToolbarViewModel(),
                attributedText: .constant(content),
                placeholder: ""
            )
        }))
        let textView = try screen.textView()

        #expect(abs(textView.bounds.height - Reference(textView).height) <= 1)
        try expectBarMatchesQuote(in: textView)
    }

    private func expectBarMatchesQuote(in textView: BlockquoteTextView) throws {
        let bars = (textView.layer.sublayers ?? [])
            .compactMap { ($0 as? CAShapeLayer)?.path?.boundingBox }
        let bar = try #require(bars.first)
        let quote = try #require(Reference(textView).quoteRange)

        #expect(bars.count == 1)
        #expect(abs(bar.minY - quote.lowerBound) <= 1)
        #expect(abs(bar.maxY - quote.upperBound) <= 1)
    }
}

// MARK: - Screen

/// 공지 상세처럼 스크롤 뷰 안에 본문을 올린 화면.
@MainActor
private final class Screen {
    private let window: UIWindow
    private let host: UIHostingController<AnyView>

    convenience init(markdown: String, width: CGFloat) {
        self.init(width: width, content: Self.content(markdown))
    }

    init(width: CGFloat, content: AnyView) {
        host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 800))
        window.rootViewController = host
        window.isHidden = false
        layout()
    }

    func update(markdown: String) {
        host.rootView = Self.content(markdown)
        layout()
    }

    func resize(width: CGFloat) {
        window.frame.size.width = width
        host.view.frame = window.bounds
        layout()
    }

    func textView() throws -> BlockquoteTextView {
        try #require(Self.findTextView(in: host.view))
    }

    private func layout() {
        for _ in 0..<3 {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private static func content(_ markdown: String) -> AnyView {
        AnyView(ScrollView {
            MarkdownRenderedView(markdown: markdown)
                .frame(maxWidth: .infinity, alignment: .leading)
        })
    }

    private static func findTextView(in view: UIView) -> BlockquoteTextView? {
        if let textView = view as? BlockquoteTextView { return textView }
        return view.subviews.lazy.compactMap(findTextView).first
    }
}

// MARK: - Reference

/// 화면의 텍스트 뷰와 분리된 TextKit 스택으로 같은 본문을 같은 폭에 배치한 기준값.
@MainActor
private struct Reference {
    let height: CGFloat
    let quoteRange: ClosedRange<CGFloat>?

    init(_ textView: UITextView) {
        let storage = NSTextStorage(attributedString: textView.attributedText)
        let layoutManager = NSLayoutManager()
        let inset = textView.textContainerInset
        let container = NSTextContainer(size: CGSize(
            width: textView.bounds.width - inset.left - inset.right,
            height: CGFloat.greatestFiniteMagnitude
        ))
        container.lineFragmentPadding = textView.textContainer.lineFragmentPadding
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)
        height = layoutManager.usedRect(for: container).height + inset.top + inset.bottom

        var quoteRect = CGRect.null
        storage.enumerateAttribute(
            .editorBlockquote, in: NSRange(location: 0, length: storage.length)
        ) { value, range, _ in
            guard (value as? Bool) == true else { return }
            let glyphs = layoutManager.glyphRange(
                forCharacterRange: range, actualCharacterRange: nil
            )
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
                quoteRect = quoteRect.union(used)
            }
        }
        quoteRange = quoteRect.isNull
            ? nil : (quoteRect.minY + inset.top)...(quoteRect.maxY + inset.top)
    }
}
