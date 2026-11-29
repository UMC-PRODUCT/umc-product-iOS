//
//  CommunitySplitSelectionTests.swift
//  CommunityPresentationTests
//
//  Created by euijjang97 on 11/2/26.
//

import SwiftUI
import Testing
@testable import CommunityPresentation

@Suite("Community split selection")
struct CommunitySplitSelectionTests {
    private let room = CommunityDestination.threadRoom(threadId: "room", title: "대화")

    @Test("빈 선택과 단일 채팅방만 교체할 수 있다")
    func allowsNoSelectionAndRoom() {
        let empty = NavigationPath()
        #expect(CommunitySplitSelection.canReplaceRoom(path: empty, root: nil))
        #expect(CommunitySplitSelection.canReplaceRoom(path: empty, root: AnyHashable(room)))
        #expect(!CommunitySplitSelection.canReplaceRoom(path: empty, root: "other"))
    }

    @Test("새 스레드 초안과 채팅방 하위 경로를 보존한다")
    func preservesFormsAndNestedNavigation() {
        #expect(!CommunitySplitSelection.canReplaceRoom(
            path: NavigationPath(), root: AnyHashable(CommunityDestination.threadCreate)
        ))
        var nested = NavigationPath()
        nested.append(CommunityDestination.threadMembers(threadId: "room"))
        #expect(!CommunitySplitSelection.canReplaceRoom(path: nested, root: AnyHashable(room)))
    }
}
