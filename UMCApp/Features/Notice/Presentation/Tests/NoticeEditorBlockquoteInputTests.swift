//
//  NoticeEditorBlockquoteInputTests.swift
//  NoticePresentationTests
//
//  Created by euijjang97 on 12/4/26.
//

import SwiftUI
import Testing
import UIKit
@testable import NoticePresentation

/// 공지 에디터 인용 단락에서 입력할 때 인용이 유지되거나 풀리는 규칙을 확인한다.
@Suite("Notice editor blockquote input")
@MainActor
struct NoticeEditorBlockquoteInputTests {

    // MARK: - Function

    @Test("한글 자판이 앞 글자를 바꿔치기해도 인용 줄이 유지된다")
    func koreanCompositionKeepsBlockquote() {
        let editor = Editor(markdown: "첫 문단\n> 인용 첫 줄")
        editor.pressReturn()
        editor.insert("ㄱ")
        editor.composeLastCharacter(into: "가")
        editor.composeLastCharacter(into: "간")

        #expect(editor.currentParagraphText == "간")
        #expect(editor.isCurrentParagraphBlockquote)
        #expect(editor.isTypingBlockquote)
        #expect(editor.serialized.hasSuffix("> 인용 첫 줄\n> 간"))
    }

    @Test("기존 인용 줄 맨 앞에 한글을 조합해도 저장 결과가 인용으로 남는다")
    func koreanCompositionAtParagraphStartKeepsBlockquote() {
        let editor = Editor(markdown: "첫 문단\n> 인용")
        editor.moveCursor(toStartOfLastParagraph: ())
        editor.insert("ㄱ")
        editor.composeLastCharacter(into: "가")

        #expect(editor.isCurrentParagraphBlockquote)
        #expect(editor.serialized.hasSuffix("> 가인용"))
    }

    @Test("영문 입력은 인용 줄을 그대로 유지한다")
    func englishInputKeepsBlockquote() {
        let editor = Editor(markdown: "첫 문단\n> Quote")
        editor.pressReturn()
        editor.insert("a")
        editor.insert("b")

        #expect(editor.currentParagraphText == "ab")
        #expect(editor.isCurrentParagraphBlockquote)
    }

    @Test("빈 인용 줄에서 엔터를 치면 인용이 풀린다")
    func returnOnEmptyBlockquoteExits() {
        let editor = Editor(markdown: "첫 문단\n> 인용 첫 줄")
        editor.pressReturn()
        editor.pressReturn()
        editor.insert("ㄴ")
        editor.composeLastCharacter(into: "나")

        #expect(editor.currentParagraphText == "나")
        #expect(!editor.isCurrentParagraphBlockquote)
        #expect(!editor.isTypingBlockquote)
    }

    @Test("인용 줄을 백스페이스로 윗 일반 줄에 합쳐도 그 줄을 인용으로 바꾸지 않는다")
    func mergingIntoNormalParagraphDoesNotSpreadBlockquote() {
        let editor = Editor(markdown: "일반 문단\n> 인용")
        editor.moveCursor(toStartOfLastParagraph: ())
        editor.deleteBackward()

        #expect(editor.currentParagraphText == "일반 문단인용")
        #expect(!editor.isBlockquote(at: 0))
    }
}

// MARK: - Editor

/// 에디터 코디네이터에 UIKit이 보내는 것과 같은 순서로 입력을 흘려보낸다.
@MainActor
private final class Editor {
    let textView = BlockquoteTextView()
    private let coordinator: RichTextCoordinator
    private let toolbarViewModel = EditorToolbarViewModel()

    init(markdown: String) {
        let content = MarkdownSerializer.deserialize(markdown, baseFont: .systemFont(ofSize: 16))
        coordinator = RichTextCoordinator(parent: RichTextViewRepresentable(
            toolbarViewModel: toolbarViewModel,
            attributedText: .constant(content),
            placeholder: ""
        ))
        textView.delegate = coordinator
        textView.attributedText = content
        toolbarViewModel.textStorage = textView.textStorage
        toolbarViewModel.textView = textView
        textView.selectedRange = NSRange(location: textView.textStorage.length, length: 0)
        textView.typingAttributes = textView.textStorage.attributes(
            at: textView.textStorage.length - 1, effectiveRange: nil
        )
    }

    var currentParagraphRange: NSRange {
        let storage = textView.textStorage
        return (storage.string as NSString).paragraphRange(
            for: NSRange(location: min(textView.selectedRange.location, storage.length), length: 0)
        )
    }

    var currentParagraphText: String {
        (textView.textStorage.string as NSString).substring(with: currentParagraphRange)
            .trimmingCharacters(in: .newlines)
    }

    var isCurrentParagraphBlockquote: Bool {
        let range = currentParagraphRange
        guard range.length > 0 else { return false }
        var allQuoted = true
        textView.textStorage.enumerateAttribute(.editorBlockquote, in: range) { value, _, _ in
            if (value as? Bool) != true { allQuoted = false }
        }
        return allQuoted
    }

    var isTypingBlockquote: Bool {
        (textView.typingAttributes[.editorBlockquote] as? Bool) == true
    }

    var serialized: String {
        MarkdownSerializer.serialize(textView.attributedText)
    }

    func isBlockquote(at location: Int) -> Bool {
        (textView.textStorage.attribute(.editorBlockquote, at: location, effectiveRange: nil)
            as? Bool) == true
    }

    func moveCursor(toStartOfLastParagraph: Void) {
        let storage = textView.textStorage
        let range = (storage.string as NSString).paragraphRange(
            for: NSRange(location: storage.length, length: 0)
        )
        let start = range.location < storage.length
            ? range.location
            : (storage.string as NSString).paragraphRange(
                for: NSRange(location: storage.length - 1, length: 0)
            ).location
        textView.selectedRange = NSRange(location: start, length: 0)
        textView.typingAttributes = storage.attributes(at: start, effectiveRange: nil)
    }

    func pressReturn() {
        let range = textView.selectedRange
        if coordinator.textView(textView, shouldChangeTextIn: range, replacementText: "\n") {
            apply(text: "\n", range: range, attributes: textView.typingAttributes)
        }
    }

    func insert(_ text: String) {
        let range = textView.selectedRange
        let allowed = coordinator.textView(
            textView, shouldChangeTextIn: range, replacementText: text
        )
        guard allowed else { return }
        apply(text: text, range: range, attributes: textView.typingAttributes)
    }

    /// 한글 자판은 모음이 오면 앞 글자를 지우고 조합된 글자를 넣는다.
    /// 이때 들어가는 글자에는 앱이 붙인 인용 표시가 빠지고 글꼴·문단 스타일만 남는다.
    func composeLastCharacter(into composed: String) {
        let cursor = textView.selectedRange.location
        let previous = NSRange(location: cursor - 1, length: 1)
        _ = coordinator.textView(
            textView, shouldChangeTextIn: NSRange(location: cursor, length: 0),
            replacementText: "ㅏ"
        )
        let kept = textView.textStorage.attributes(at: previous.location, effectiveRange: nil)
            .filter { $0.key == .font || $0.key == .paragraphStyle }
        apply(text: composed, range: previous, attributes: kept)
    }

    func deleteBackward() {
        let cursor = textView.selectedRange.location
        let range = NSRange(location: cursor - 1, length: 1)
        if coordinator.textView(textView, shouldChangeTextIn: range, replacementText: "") {
            apply(text: "", range: range, attributes: textView.typingAttributes)
        }
    }

    private func apply(
        text: String,
        range: NSRange,
        attributes: [NSAttributedString.Key: Any]
    ) {
        textView.textStorage.replaceCharacters(
            in: range,
            with: NSAttributedString(string: text, attributes: attributes)
        )
        let cursor = range.location + (text as NSString).length
        textView.selectedRange = NSRange(location: cursor, length: 0)
        textView.typingAttributes = attributes
        coordinator.textViewDidChange(textView)
    }
}
