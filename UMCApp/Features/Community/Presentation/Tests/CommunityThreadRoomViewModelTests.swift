//
//  CommunityThreadRoomViewModelTests.swift
//  CommunityPresentationTests
//
//  Created by euijjang97 on 8/12/26.
//

import Foundation
import Testing
import UIKit
import CommunityDomain
import CoreDomain
import UMCFoundation
@testable import CommunityPresentation

// MARK: - Test Double

/// 호출을 기록하고 결과를 미리 심어 두는 UseCase 대역.
///
/// 스위트가 `@MainActor` 라 대역도 같은 격리에 두면 `await` 없이 기록을 검증할 수 있다.
/// 대신 액터 hop 이 없어 "전송 in-flight 중 에코 도착" 같은 경합은 재현할 수 없다 —
/// 그건 아래 `GatedRoomUseCase` 가 맡는다.
@MainActor
private final class StubRoomUseCase: CommunityThreadRoomUseCaseProtocol {
    var blockedIds: Set<String> = []
    var blockError: Error?
    func fetchBlockedMemberIds() async throws -> Set<String> { blockedIds }
    func setMemberBlocked(memberId: String, isBlocked: Bool) async throws -> Bool {
        if let blockError { throw blockError }
        if isBlocked { blockedIds.insert(memberId) } else { blockedIds.remove(memberId) }
        return isBlocked
    }


    struct ReactionCall: Equatable {
        let messageId: String
        let emoji: String
    }

    struct ReportCall: Equatable {
        let messageId: String
        let reason: ThreadMessageReportReason
    }

    /// 인용·멘션이 전송 페이로드에 실렸는지 확인하는 데 쓴다.
    struct SendCall: Equatable {
        let content: String
        let replyToId: String?
        let mentionedMemberIds: [String]
    }

    struct EditCall: Equatable {
        let messageId: String
        let commandId: String
        let content: String
    }

    var thread = makeThread()
    var members: [ThreadMember] = []
    var loadMembersError: Error?
    var pages: [String?: ThreadMessagePage] = [:]
    var sendError: Error?
    var loadThreadError: Error?
    var gatesNextThread = false
    var loadThreadGate: CheckedContinuation<Void, Never>?
    var loadMessagesError: Error?
    var loadMessagesGate: CheckedContinuation<Void, Never>?
    var gatesMessages = false
    private(set) var messageLoadCount = 0
    var reactionError: Error?
    var deleteError: Error?
    var editError: Error?
    var reportError: Error?
    var uploadError: Error?
    /// 구독하자마자 흘려보낼 신호. 다 흘리면 스트림이 끝나 `observeRealtime()` 이 반환한다.
    var pendingSignals: [CommunityRealtimeSignal] = []
    var keepsRealtimeOpen = false
    var signalContinuation: AsyncStream<CommunityRealtimeSignal>.Continuation?

    private(set) var sentContents: [String] = []
    private(set) var sentClientMessageIds: [String] = []
    private(set) var sendCalls: [SendCall] = []
    private(set) var loadMembersCount = 0
    private(set) var readWatermarks: [String] = []
    private(set) var loadThreadCount = 0
    private(set) var addedReactions: [ReactionCall] = []
    private(set) var removedReactions: [ReactionCall] = []
    private(set) var deletedMessageIds: [String] = []
    private(set) var editCalls: [EditCall] = []
    private(set) var reportCalls: [ReportCall] = []
    private(set) var uploadedImages: [Data] = []
    private(set) var imageSendCalls: [[String]] = []

    func loadThread(threadId: String) async throws -> CommunityThread {
        loadThreadCount += 1
        let error = loadThreadError
        let snapshot = thread
        if gatesNextThread {
            gatesNextThread = false
            await withCheckedContinuation { loadThreadGate = $0 }
        }
        if let error { throw error }
        return snapshot
    }

    func loadMessages(threadId: String, before: String?) async throws -> ThreadMessagePage {
        messageLoadCount += 1
        let page = pages[before] ?? ThreadMessagePage(messages: [], hasMore: false, nextBefore: nil)
        if gatesMessages {
            await withCheckedContinuation { loadMessagesGate = $0 }
        }
        if let loadMessagesError { throw loadMessagesError }
        return page
    }

    func loadMembers(threadId: String) async throws -> [ThreadMember] {
        loadMembersCount += 1
        if let loadMembersError { throw loadMembersError }
        return members
    }

    func send(
        threadId: String,
        clientMessageId: String,
        content: String,
        replyToId: String?,
        mentionedMemberIds: [String]
    ) async throws {
        sentClientMessageIds.append(clientMessageId)
        sentContents.append(content)
        sendCalls.append(
            SendCall(
                content: content,
                replyToId: replyToId,
                mentionedMemberIds: mentionedMemberIds
            )
        )
        if let sendError { throw sendError }
    }

    func uploadImage(jpegData: Data) async throws -> String {
        uploadedImages.append(jpegData)
        if let uploadError { throw uploadError }
        return "file-\(uploadedImages.count)"
    }

    func sendImage(
        threadId: String,
        clientMessageId: String,
        fileMetadataIds: [String]
    ) async throws {
        sentClientMessageIds.append(clientMessageId)
        imageSendCalls.append(fileMetadataIds)
        if let sendError { throw sendError }
    }

    func markRead(threadId: String, lastReadMessageId: String) async throws {
        readWatermarks.append(lastReadMessageId)
    }

    func addReaction(threadId: String, messageId: String, emoji: String) async throws {
        addedReactions.append(ReactionCall(messageId: messageId, emoji: emoji))
        if let reactionError { throw reactionError }
    }

    func removeReaction(threadId: String, messageId: String, emoji: String) async throws {
        removedReactions.append(ReactionCall(messageId: messageId, emoji: emoji))
        if let reactionError { throw reactionError }
    }

    func deleteMessage(threadId: String, messageId: String) async throws {
        deletedMessageIds.append(messageId)
        if let deleteError { throw deleteError }
    }

    func editMessage(
        threadId: String,
        messageId: String,
        commandId: String,
        content: String
    ) async throws {
        editCalls.append(EditCall(messageId: messageId, commandId: commandId, content: content))
        if let editError { throw editError }
    }

    func reportMessage(messageId: String, reason: ThreadMessageReportReason) async throws {
        reportCalls.append(ReportCall(messageId: messageId, reason: reason))
        if let reportError { throw reportError }
    }

    func startRealtime() async {}

    func signals() async -> AsyncStream<CommunityRealtimeSignal> {
        let signals = pendingSignals
        return AsyncStream { continuation in
            signals.forEach { continuation.yield($0) }
            if keepsRealtimeOpen {
                signalContinuation = continuation
            } else {
                continuation.finish()
            }
        }
    }
}

/// `send` 를 게이트에 묶어 두는 대역.
///
/// `@MainActor` 대역은 VM 과 같은 격리라 `await` 에서 hop 이 없어 전송 도중 다른 코드가 끼어드는
/// 순서를 만들 수 없다. 경합 계약을 잠그려면 실제로 격리를 넘어야 한다 (Data 레이어 선례와 동일).
private actor GatedRoomUseCase: CommunityThreadRoomUseCaseProtocol {
    func fetchBlockedMemberIds() async throws -> Set<String> { [] }
    func setMemberBlocked(memberId: String, isBlocked: Bool) async throws -> Bool { isBlocked }


    private var sendGate: CheckedContinuation<Void, Never>?
    private var arrivalWaiter: CheckedContinuation<Void, Never>?
    private var hasEnteredSend = false
    private var sendError: Error?

    private var loadGate: CheckedContinuation<Void, Never>?
    private var loadWaiter: CheckedContinuation<Void, Never>?
    private var hasEnteredLoad = false
    private var gatesLoad = false
    private(set) var loadCount = 0
    private var loadedMessages: [ThreadMessage] = []

    func loadThread(threadId: String) async throws -> CommunityThread { makeThread() }

    func loadMessages(threadId: String, before: String?) async throws -> ThreadMessagePage {
        loadCount += 1
        let snapshot = loadedMessages
        guard gatesLoad else {
            return ThreadMessagePage(messages: snapshot, hasMore: false, nextBefore: nil)
        }
        hasEnteredLoad = true
        loadWaiter?.resume()
        loadWaiter = nil

        await withCheckedContinuation { loadGate = $0 }
        return ThreadMessagePage(messages: snapshot, hasMore: false, nextBefore: nil)
    }

    func loadMembers(threadId: String) async throws -> [ThreadMember] { [] }

    func send(
        threadId: String,
        clientMessageId: String,
        content: String,
        replyToId: String?,
        mentionedMemberIds: [String]
    ) async throws {
        hasEnteredSend = true
        arrivalWaiter?.resume()
        arrivalWaiter = nil

        await withCheckedContinuation { sendGate = $0 }
        if let sendError { throw sendError }
    }

    func uploadImage(jpegData: Data) async throws -> String { "" }

    func sendImage(
        threadId: String,
        clientMessageId: String,
        fileMetadataIds: [String]
    ) async throws {}

    func markRead(threadId: String, lastReadMessageId: String) async throws {}

    func addReaction(threadId: String, messageId: String, emoji: String) async throws {}

    func removeReaction(threadId: String, messageId: String, emoji: String) async throws {}

    func deleteMessage(threadId: String, messageId: String) async throws {}

    func editMessage(
        threadId: String,
        messageId: String,
        commandId: String,
        content: String
    ) async throws {}

    func reportMessage(messageId: String, reason: ThreadMessageReportReason) async throws {}

    func startRealtime() async {}

    func signals() async -> AsyncStream<CommunityRealtimeSignal> {
        AsyncStream { $0.finish() }
    }

    /// `send` 가 게이트에 걸릴 때까지 기다린다.
    func waitUntilSending() async {
        guard !hasEnteredSend else { return }
        await withCheckedContinuation { arrivalWaiter = $0 }
    }

    func releaseSend(throwing error: Error?) {
        sendError = error
        sendGate?.resume()
        sendGate = nil
    }

    func enableLoadGate() {
        gatesLoad = true
    }

    /// `loadMessages` 가 게이트에 걸릴 때까지 기다린다.
    func waitUntilLoading() async {
        guard !hasEnteredLoad else { return }
        await withCheckedContinuation { loadWaiter = $0 }
    }

    func setLoadedMessages(_ messages: [ThreadMessage]) { loadedMessages = messages }

    func releaseLoad() {
        gatesLoad = false
        loadGate?.resume()
        loadGate = nil
    }
}

/// 헤더 ⋯ 메뉴가 부르는 리스트 UseCase 대역 (#1138).
///
/// 리스트 스위트에도 같은 이름의 대역이 있지만 둘 다 `private` 이라 파일 밖으로 나가지 않는다 —
/// 공유 대역으로 끌어올리면 한쪽 스위트의 필요가 다른 쪽 대역을 계속 부풀린다.
@MainActor
private final class StubThreadListUseCase: CommunityThreadListUseCaseProtocol {

    var commandError: Error?

    private(set) var pinCalls: [(threadId: String, isPinned: Bool)] = []
    private(set) var muteCalls: [(threadId: String, isMuted: Bool)] = []
    private(set) var leaveCalls: [String] = []
    private(set) var acknowledgeKickCalls: [String] = []
    private(set) var deleteCalls: [String] = []

    func loadThreads(
        filter: CommunityThreadFilter,
        query: String?,
        offset: Int
    ) async throws -> CommunityThreadPage {
        CommunityThreadPage(pinned: [], threads: [], nextOffset: nil, total: "0")
    }

    func togglePin(threadId: String, isPinned: Bool) async throws {
        pinCalls.append((threadId, isPinned))
        if let commandError { throw commandError }
    }

    func toggleMute(threadId: String, isMuted: Bool) async throws {
        muteCalls.append((threadId, isMuted))
        if let commandError { throw commandError }
    }

    func leave(threadId: String) async throws {
        leaveCalls.append(threadId)
        if let commandError { throw commandError }
    }

    func acknowledgeKick(threadId: String) async throws {
        acknowledgeKickCalls.append(threadId)
        if let commandError { throw commandError }
    }

    func deleteThread(threadId: String) async throws {
        deleteCalls.append(threadId)
        if let commandError { throw commandError }
    }
}

/// 요약기 대역.
///
/// 프로토콜이 `Sendable` 이고 `isAvailable` 이 동기 요구 사항이라 `@MainActor` 로 격리하면
/// 만족시킬 수 없다. 실제로 만지는 쪽은 `@MainActor` 인 스위트와 ViewModel 뿐이라 `@unchecked`
/// 로 잠근다 (같은 이유로 격리를 넘어야 하는 경합 검증은 아래 `GatedSummarizer` 가 맡는다).
private final class StubSummarizer: ThreadSummarizing, @unchecked Sendable {

    var isAvailable: Bool
    var result: Result<ThreadSummary, Error>

    private(set) var receivedMessages: [ThreadMessage] = []
    private(set) var receivedMemberName: String?
    private(set) var callCount = 0

    init(
        isAvailable: Bool = true,
        result: Result<ThreadSummary, Error> = .success(
            ThreadSummary(bullets: ["일정이 정해졌어요"], actionItems: ["회비 납부하기"])
        )
    ) {
        self.isAvailable = isAvailable
        self.result = result
    }

    func summarize(
        messages: [ThreadMessage],
        currentMemberName: String?
    ) async throws -> ThreadSummary {
        callCount += 1
        receivedMessages = messages
        receivedMemberName = currentMemberName
        return try result.get()
    }
}

/// 요약을 게이트에 묶어 두는 대역. 진행 중 상태(`.loading`)를 관찰하려면 실제로 멈춰 세워야 한다.
private actor GatedSummarizer: ThreadSummarizing {

    nonisolated let isAvailable = true

    private var gate: CheckedContinuation<Void, Never>?
    private var arrivalWaiter: CheckedContinuation<Void, Never>?
    private var hasEntered = false

    func summarize(
        messages: [ThreadMessage],
        currentMemberName: String?
    ) async throws -> ThreadSummary {
        hasEntered = true
        arrivalWaiter?.resume()
        arrivalWaiter = nil

        await withCheckedContinuation { gate = $0 }
        return ThreadSummary(bullets: ["요약"], actionItems: [])
    }

    /// `summarize` 가 게이트에 걸릴 때까지 기다린다.
    func waitUntilSummarizing() async {
        guard !hasEntered else { return }
        await withCheckedContinuation { arrivalWaiter = $0 }
    }

    func release() {
        hasEntered = false
        gate?.resume()
        gate = nil
    }
}

private func makeThread(
    isJoined: Bool = true,
    memberCount: String = "3",
    unreadCount: String = "0",
    myRole: ThreadMemberRole = .member,
    isPinned: Bool = false,
    isMuted: Bool = false,
    shareURL: String? = nil
) -> CommunityThread {
    CommunityThread(
        id: "1",
        title: "스레드",
        description: "",
        category: .free,
        icon: "",
        memberCount: memberCount,
        unreadCount: unreadCount,
        maxMembers: "20",
        isPinned: isPinned,
        isMuted: isMuted,
        isJoined: isJoined,
        myRole: myRole,
        lastMessage: nil,
        createdBy: "1",
        createdAt: Date(timeIntervalSince1970: 0),
        updatedAt: Date(timeIntervalSince1970: 0),
        shareURL: shareURL,
        deletedAt: nil
    )
}

private func makeMessage(
    id: String,
    threadId: String = "1",
    content: String = "본문",
    clientMessageId: String? = nil,
    senderId: String = "9",
    reactions: [ThreadMessageReaction] = [],
    createdAt: TimeInterval = 0
) -> ThreadMessage {
    ThreadMessage(
        id: id,
        threadId: threadId,
        senderId: senderId,
        senderName: "정의진",
        content: content,
        type: .text,
        files: [],
        mentions: [],
        replyTo: nil,
        reactions: reactions,
        clientMessageId: clientMessageId,
        createdAt: Date(timeIntervalSince1970: createdAt),
        editedAt: nil,
        deletedAt: nil,
        deliveryState: .sent
    )
}

private func makeMember(
    id: String,
    name: String,
    role: ThreadMemberRole = .member
) -> ThreadMember {
    ThreadMember(id: id, name: name, part: "iOS", profileImageURL: nil, role: role)
}

// MARK: - Tests

@Suite("CommunityThreadRoomViewModel")
@MainActor
struct CommunityThreadRoomViewModelTests {
    @Test("차단 메시지는 해제 전까지 숨긴다")
    func blockedMessagesStayHidden() {
        let viewModel = makeViewModel(StubRoomUseCase())
        var first = makeMessage(id: "blocked1", senderId: "other")
        first.isSenderBlocked = true
        var second = makeMessage(id: "blocked2", senderId: "other")
        second.isSenderBlocked = true
        #expect(viewModel.isMessageHidden(first))
        #expect(viewModel.isMessageHidden(second))
    }

    @Test("프로필과 메시지 메뉴는 같은 차단 상태로 원문과 보유 요약을 보호한다")
    func profileAndMessageMenuShareBlockingState() async throws {
        let store = MemberBlockStore(
            repository: SharedBlockRepositoryStub(), currentMemberId: "9"
        )
        let state = CommunityMemberBlockState(store: store)
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "10", content: "숨길 본문", senderId: "8")
        useCase.pages[nil] = ThreadMessagePage(
            messages: [message], hasMore: false, nextBefore: nil
        )
        let viewModel = CommunityThreadRoomViewModel(
            threadId: "1", useCase: useCase, listUseCase: StubThreadListUseCase(),
            errorHandler: ErrorHandler(), summarizer: StubSummarizer(),
            currentMemberId: "9", blockState: state
        )
        await viewModel.load()
        viewModel.requestReply(message)
        viewModel.requestReport(message)
        viewModel.summary = .loaded(ThreadSummary(bullets: ["숨길 요약"], actionItems: []))
        try await store.setBlocked(true, memberId: "8")
        #expect(state.memberIds == ["8"])
        #expect(state.hidesUnverifiedPreviews)
        #expect(viewModel.messages.first?.content == "차단한 사용자의 메시지예요.")
        #expect(viewModel.replyTarget == nil)
        #expect(viewModel.reportTarget == nil)
        #expect(viewModel.summary.isIdle)
        #expect(!viewModel.canReply(message))
        await viewModel.setMemberBlocked(message, isBlocked: false)
        #expect(!store.isBlocked("8"))
        #expect(!state.hidesUnverifiedPreviews)
        #expect(viewModel.messages.first?.content == "숨길 본문")
    }

    @Test("본인 메시지는 잘못된 차단 플래그가 있어도 숨기지 않는다")
    func ownMessageIsNotHidden() {
        let viewModel = makeViewModel(StubRoomUseCase())
        var message = makeMessage(id: "mine")
        message.isSenderBlocked = true
        #expect(!viewModel.isMessageHidden(message))
    }


    /// `currentMemberId` 는 항상 주입한다 — 기본값은 실제 `UserDefaults` 를 읽어 테스트가
    /// 로컬 로그인 상태에 끌려간다.
    private func makeViewModel(
        _ useCase: StubRoomUseCase,
        listUseCase: CommunityThreadListUseCaseProtocol? = nil,
        errorHandler: ErrorHandler = ErrorHandler(),
        summarizer: ThreadSummarizing = StubSummarizer(),
        currentMemberId: String? = "9",
        sendTimeout: Duration = .seconds(15)
    ) -> CommunityThreadRoomViewModel {
        CommunityThreadRoomViewModel(
            threadId: "1",
            useCase: useCase,
            listUseCase: listUseCase ?? StubThreadListUseCase(),
            errorHandler: errorHandler,
            summarizer: summarizer,
            currentMemberId: currentMemberId,
            sendTimeout: sendTimeout
        )
    }

    /// 반응·삭제는 이미 서버에 있는 메시지에만 걸린다. 그 상태를 매번 만들지 않게 묶어 둔다.
    private func makeLoadedViewModel(
        _ useCase: StubRoomUseCase,
        with message: ThreadMessage,
        errorHandler: ErrorHandler = ErrorHandler()
    ) async -> CommunityThreadRoomViewModel {
        useCase.pages[nil] = ThreadMessagePage(
            messages: [message],
            hasMore: false,
            nextBefore: nil
        )
        let viewModel = makeViewModel(useCase, errorHandler: errorHandler)
        await viewModel.load()
        return viewModel
    }

    /// 언스트럭처드 `Task`(타임아웃 감시·워터마크 디바운스·멤버십 재확인)를 기다린다.
    /// 상한은 `.timeLimit` 트레이트가 잡으므로 여기서 횟수를 세지 않는다.
    private func waitUntil(_ condition: () -> Bool) async {
        while !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("금지어 메시지는 전송·낙관적 버블 없이 초안을 보존한다")
    func prohibitedDraftIsPreserved() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        viewModel.draft = "씨 발"
        #expect(viewModel.canSend)
        await viewModel.send()
        #expect(useCase.sentContents.isEmpty)
        #expect(viewModel.messages.isEmpty)
        #expect(viewModel.draft == "씨 발")
        #expect(viewModel.composerValidationMessage != nil)
        viewModel.draft = "안녕하세요"
        #expect(viewModel.composerValidationMessage == nil)
        await viewModel.send()
        #expect(useCase.sentContents == ["안녕하세요"])
    }

    @Test("금지어 수정은 원문·수정 모드·초안을 보존한다")
    func prohibitedEditIsPreserved() async {
        let useCase = StubRoomUseCase()
        let original = makeMessage(id: "10", content: "원래 내용")
        let viewModel = await makeLoadedViewModel(useCase, with: original)
        viewModel.requestEdit(original)
        viewModel.draft = "개인정보 뿌리겠다"
        await viewModel.send()
        #expect(useCase.editCalls.isEmpty)
        #expect(viewModel.messages.first?.content == "원래 내용")
        #expect(viewModel.editTarget?.id == "10")
        #expect(viewModel.draft == "개인정보 뿌리겠다")
        #expect(viewModel.composerValidationMessage != nil)
    }

    @Test("차단 성공은 기존 메시지와 늦은 실시간 원문을 숨기고 인용을 비운다")
    func blockingRedactsHistoryAndRealtime() async {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "10", content: "숨길 본문", senderId: "8")
        let viewModel = await makeLoadedViewModel(useCase, with: message)
        viewModel.requestReply(message)
        await viewModel.setMemberBlocked(message, isBlocked: true)
        #expect(viewModel.messages.first?.isSenderBlocked == true)
        #expect(viewModel.messages.first?.content == "차단한 사용자의 메시지예요.")
        #expect(viewModel.replyTarget == nil)
        viewModel.apply(.messageCreated(
            threadId: "1", message: message, clientMessageId: nil
        ))
        #expect(viewModel.messages.first?.content == "차단한 사용자의 메시지예요.")
        #expect(!viewModel.canReply(message))
        #expect(!viewModel.canReport(message))
        await viewModel.setMemberBlocked(message, isBlocked: false)
        #expect(viewModel.messages.first?.content == "숨길 본문")
    }

    @Test("다른 방에서 차단이 바뀌어도 기존 인용 신고 요약은 즉시 숨긴다")
    func sharedBlockChangeInvalidatesRetainedContent() async {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "10", content: "숨길 본문", senderId: "8")
        let viewModel = await makeLoadedViewModel(useCase, with: message)
        viewModel.requestReply(message)
        viewModel.requestReport(message)
        viewModel.summary = .loaded(ThreadSummary(bullets: ["숨길 요약"], actionItems: []))
        let revision = viewModel.blockState.revision
        viewModel.blockState.set(memberId: "8", isBlocked: true)
        // 먼저 시작했던 다른 목록 조회가 차단 결정을 되돌리지 않는다.
        viewModel.blockState.replace([], ifRevision: revision)
        #expect(viewModel.blockState.memberIds.contains("8"))
        #expect(viewModel.replyTarget == nil)
        #expect(viewModel.reportTarget == nil)
        #expect(viewModel.summary.isIdle)
        #expect(viewModel.messages.first?.isSenderBlocked == true)
    }

    @Test("차단 실패는 현재 메시지와 차단 상태를 보존한다")
    func failedBlockPreservesMessages() async {
        let useCase = StubRoomUseCase()
        useCase.blockError = URLError(.notConnectedToInternet)
        let message = makeMessage(id: "10", content: "기존 본문", senderId: "8")
        let viewModel = await makeLoadedViewModel(useCase, with: message)
        await viewModel.setMemberBlocked(message, isBlocked: true)
        #expect(viewModel.messages.first?.content == "기존 본문")
        #expect(!viewModel.blockState.memberIds.contains("8"))
        #expect(!viewModel.blockState.isUpdating)
    }

    @Test("차단 후 완료된 이전 요약 결과는 폐기한다")
    func blockingInvalidatesInflightSummary() async {
        let useCase = StubRoomUseCase()
        let summarizer = GatedSummarizer()
        let message = makeMessage(id: "10", senderId: "8")
        useCase.pages[nil] = ThreadMessagePage(messages: [message], hasMore: false, nextBefore: nil)
        let viewModel = makeViewModel(useCase, summarizer: summarizer)
        await viewModel.load()
        let task = Task { await viewModel.requestSummary() }
        await summarizer.waitUntilSummarizing()
        await viewModel.setMemberBlocked(message, isBlocked: true)
        await summarizer.release()
        await task.value
        #expect(viewModel.summary.isIdle)
    }

    // MARK: - Load

    @Test("서버가 최신순으로 주므로 화면에는 뒤집어 담는다")
    func reversesHistoryForDisplay() async {
        let useCase = StubRoomUseCase()
        useCase.pages[nil] = ThreadMessagePage(
            messages: [
                makeMessage(id: "3", createdAt: 300),
                makeMessage(id: "2", createdAt: 200),
                makeMessage(id: "1", createdAt: 100)
            ],
            hasMore: false,
            nextBefore: nil
        )
        let viewModel = makeViewModel(useCase)

        await viewModel.load()

        #expect(viewModel.messages.map(\.id) == ["1", "2", "3"])
    }

    @Test("첫 로드 실패는 화면 내 인라인 상태로 남는다 — 전역 Alert 이 아니다")
    func failedFirstLoadStaysInline() async {
        let useCase = StubRoomUseCase()
        useCase.loadMessagesError = AppError.unknown(message: "실패")
        let errorHandler = ErrorHandler()
        let viewModel = makeViewModel(useCase, errorHandler: errorHandler)

        await viewModel.load()

        #expect(viewModel.header.error != nil)
        #expect(errorHandler.currentError == nil)
    }

    @Test("이전 페이지는 앞에 붙이고, 이미 가진 메시지는 다시 넣지 않는다")
    func prependsOlderPage() async {
        let useCase = StubRoomUseCase()
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "3", createdAt: 300)],
            hasMore: true,
            nextBefore: "3"
        )
        useCase.pages["3"] = ThreadMessagePage(
            messages: [makeMessage(id: "3", createdAt: 300), makeMessage(id: "2", createdAt: 200)],
            hasMore: false,
            nextBefore: nil
        )
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        await viewModel.loadOlderIfNeeded(currentItem: makeMessage(id: "3", createdAt: 300))

        #expect(viewModel.messages.map(\.id) == ["2", "3"])
    }

    @Test("과거를 올려본 뒤 다시 load() 해도 시간순이 뒤집히지 않는다")
    func reloadAfterLoadOlderKeepsChronologicalOrder() async {
        let useCase = StubRoomUseCase()
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "3", createdAt: 300)],
            hasMore: true,
            nextBefore: "3"
        )
        useCase.pages["3"] = ThreadMessagePage(
            messages: [makeMessage(id: "2", createdAt: 200), makeMessage(id: "1", createdAt: 100)],
            hasMore: false,
            nextBefore: nil
        )
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        await viewModel.loadOlderIfNeeded(currentItem: makeMessage(id: "3", createdAt: 300))
        #expect(viewModel.messages.map(\.id) == ["1", "2", "3"])

        // load() 는 "최신 페이지로 리셋" 이다 — 커서도 되돌아가므로 과거 이력은 다시 올려 받는다.
        await viewModel.load()

        #expect(viewModel.messages.map(\.id) == ["3"])
    }

    @Test("진입하면 가장 최신 메시지로 읽음 워터마크를 보낸다", .timeLimit(.minutes(1)))
    func sendsReadWatermarkOnEntry() async {
        let useCase = StubRoomUseCase()
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "9", createdAt: 900), makeMessage(id: "8", createdAt: 800)],
            hasMore: false,
            nextBefore: nil
        )
        let viewModel = makeViewModel(useCase)

        await viewModel.load()
        await waitUntil { useCase.readWatermarks.isEmpty == false }

        #expect(useCase.readWatermarks == ["9"])
    }

    // MARK: - Read Only

    @Test("비참여자도 방에 들어와 대화를 본다 — 참여 종료 화면으로 보내지 않는다")
    func showsHistoryToNonMember() async {
        let useCase = StubRoomUseCase()
        useCase.thread = makeThread(isJoined: false)
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "5", senderId: "7", createdAt: 500)],
            hasMore: false,
            nextBefore: nil
        )
        let viewModel = makeViewModel(useCase)

        await viewModel.load()

        #expect(viewModel.ejectionNotice == nil)
        #expect(viewModel.header.value != nil)
        #expect(viewModel.messages.map(\.id) == ["5"])
        #expect(viewModel.canWrite == false)
    }

    @Test("비참여자는 읽음·반응·삭제·신고·전송을 서버로 보내지 않는다", .timeLimit(.minutes(1)))
    func sendsNoWritesAsNonMember() async throws {
        let useCase = StubRoomUseCase()
        // 나간 운영진에게도 서버는 예전 역할을 실어 준다 — 역할만 보고 열면 안 된다.
        useCase.thread = makeThread(isJoined: false, myRole: .admin)
        let message = makeMessage(id: "5", senderId: "7", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)

        await viewModel.toggleReaction(message, emoji: "👍")
        viewModel.requestDelete(message)
        viewModel.requestReport(message)
        viewModel.draft = "안녕"
        await viewModel.send()
        viewModel.markRead(upTo: message.id)
        // 워터마크는 디바운스(1초) 뒤에 나간다. 그보다 길게 기다려 안 나간 걸 확인한다.
        try await Task.sleep(for: .milliseconds(1_500))

        #expect(useCase.readWatermarks.isEmpty)
        #expect(useCase.addedReactions.isEmpty)
        #expect(useCase.removedReactions.isEmpty)
        #expect(useCase.deletedMessageIds.isEmpty)
        #expect(useCase.reportCalls.isEmpty)
        #expect(useCase.sentContents.isEmpty)
        #expect(viewModel.alertPrompt == nil)
        #expect(viewModel.reportTarget == nil)
        #expect(viewModel.canInvite == false)
        #expect(viewModel.canEditThread == false)
    }

    @Test("강퇴(403)·없음(404)·삭제(410)는 재시도 화면 대신 참여 종료 화면으로 보낸다",
          arguments: [403, 404, 410])
    func ejectsOnDefinitiveLoadFailure(statusCode: Int) async {
        let useCase = StubRoomUseCase()
        useCase.loadThreadError = AppError.network(
            .requestFailed(statusCode: statusCode, data: nil)
        )
        let viewModel = makeViewModel(useCase)

        await viewModel.load()

        #expect(viewModel.ejectionNotice != nil)
    }

    @Test("읽기 전용으로 보던 방에 초대되면 쓰기가 열린다", .timeLimit(.minutes(1)))
    func opensWritingWhenInvitedWhileReadOnly() async {
        let useCase = StubRoomUseCase()
        useCase.thread = makeThread(isJoined: false)
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        #expect(viewModel.canWrite == false)

        useCase.thread = makeThread()
        viewModel.apply(.threadInvited(thread: makeThread()))
        await waitUntil { viewModel.canWrite }

        #expect(viewModel.ejectionNotice == nil)
    }

    // MARK: - Send

    @Test("전송하면 즉시 sending 상태로 꽂히고 draft 가 비워진다")
    func insertsOptimisticMessage() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()

        #expect(viewModel.draft.isEmpty)
        #expect(viewModel.messages.count == 1)
        #expect(viewModel.messages.first?.deliveryState == .sending)
        #expect(useCase.sentContents == ["안녕"])
    }

    @Test("clientMessageId 는 서버 멱등 키라 canonical lowercase UUID 여야 한다")
    func sendsCanonicalLowercaseClientMessageId() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()

        let clientMessageId = try #require(useCase.sentClientMessageIds.first)
        #expect(clientMessageId == clientMessageId.lowercased())
        #expect(UUID(uuidString: clientMessageId) != nil)
    }

    @Test("message.created 가 오면 clientMessageId 로 낙관적 항목을 실제 메시지로 바꾼다")
    func replacesOptimisticMessageOnAck() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()
        let clientMessageId = try #require(useCase.sentClientMessageIds.first)

        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "77", content: "안녕", clientMessageId: clientMessageId),
            clientMessageId: clientMessageId
        ))

        #expect(viewModel.messages.count == 1)
        #expect(viewModel.messages.first?.id == "77")
        #expect(viewModel.messages.first?.deliveryState == .sent)
    }

    @Test("서버가 clientMessageId 를 대문자로 되돌려 줘도 같은 항목을 교체한다")
    func replacesOptimisticMessageOnUppercaseEcho() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()
        let sentId = try #require(useCase.sentClientMessageIds.first)

        let echoed = sentId.uppercased()
        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "77", content: "안녕", clientMessageId: echoed),
            clientMessageId: echoed
        ))

        #expect(viewModel.messages.count == 1)
        #expect(viewModel.messages.first?.id == "77")
        #expect(viewModel.messages.first?.deliveryState == .sent)
    }

    @Test("전송 실패는 버블만 failed 로 바꾸고 전역 Alert 을 띄우지 않는다 (스펙 §7)")
    func failedSendStaysInBubble() async {
        let useCase = StubRoomUseCase()
        useCase.sendError = AppError.unknown(message: "notConnected")
        let errorHandler = ErrorHandler()
        let viewModel = makeViewModel(useCase, errorHandler: errorHandler)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()

        #expect(viewModel.messages.first?.deliveryState == .failed)
        #expect(errorHandler.currentError == nil)
    }

    @Test("실패한 메시지는 같은 clientMessageId 로 재전송한다")
    func retriesWithSameClientMessageId() async throws {
        let useCase = StubRoomUseCase()
        useCase.sendError = AppError.unknown(message: "실패")
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()

        let failed = try #require(viewModel.messages.first)
        useCase.sendError = nil
        await viewModel.retry(failed)

        #expect(useCase.sentClientMessageIds.count == 2)
        #expect(useCase.sentClientMessageIds[0] == useCase.sentClientMessageIds[1])
        #expect(viewModel.messages.first?.deliveryState == .sending)
    }

    @Test("응답이 아예 오지 않으면 타임아웃으로 failed 가 된다", .timeLimit(.minutes(1)))
    func marksFailedOnTimeout() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, sendTimeout: .milliseconds(50))
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()
        await waitUntil { viewModel.messages.first?.deliveryState == .failed }

        #expect(viewModel.messages.first?.deliveryState == .failed)
        #expect(useCase.messageLoadCount == 1)
    }

    @Test("ACK 뒤 이벤트가 없어도 REST messageId로 복구하고 늦은 이벤트와 중복되지 않는다",
          .timeLimit(.minutes(1)))
    func recoversAcknowledgedMessage() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, sendTimeout: .milliseconds(20))
        await viewModel.load()
        viewModel.draft = "안녕"
        await viewModel.send()
        let key = try #require(useCase.sentClientMessageIds.first)
        let message = makeMessage(id: "77", content: "서버 원문")
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "78")], hasMore: true, nextBefore: "78"
        )
        useCase.pages["78"] = ThreadMessagePage(
            messages: [message], hasMore: false, nextBefore: nil
        )
        viewModel.apply(.commandAcknowledged(
            threadId: "1", commandId: key, messageId: "77",
            clientMessageId: key.uppercased(), deduplicated: true
        ))
        #expect(viewModel.messages.first?.deliveryState == .sending)
        await waitUntil { viewModel.messages.first?.deliveryState == .sent }
        #expect(viewModel.messages.map(\.id) == ["77"])
        #expect(viewModel.messages.first?.content == "서버 원문")
        #expect(useCase.messageLoadCount == 3)
        viewModel.apply(.messageCreated(threadId: "1", message: message, clientMessageId: key))
        #expect(viewModel.messages.map(\.id) == ["77"])
    }

    @Test("ACK 복구 조회가 실패하거나 메시지가 없으면 기존 실패 상태로 돌아간다",
           .timeLimit(.minutes(1)), arguments: [false, true])
    func recoveryFailureRemainsRetryable(throwsError: Bool) async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, sendTimeout: .milliseconds(20))
        await viewModel.load()
        viewModel.draft = "안녕"
        await viewModel.send()
        let key = try #require(useCase.sentClientMessageIds.first)
        viewModel.apply(.commandAcknowledged(
            threadId: "1", commandId: key, messageId: "77",
            clientMessageId: key, deduplicated: false
        ))
        if throwsError { useCase.loadMessagesError = AppError.network(.timeout) }
        await waitUntil { viewModel.messages.first?.deliveryState == .failed }
        #expect(viewModel.messages.first?.deliveryState == .failed)
        #expect(useCase.messageLoadCount == 2)
    }

    @Test("ACK 복구 도중 이벤트·나가기·재시도는 이전 REST 응답을 무효화한다",
          .timeLimit(.minutes(1)), arguments: ["event", "leave", "retry", "dispose"])
    func recoveryIgnoresStaleResponse(action: String) async throws {
        let useCase = StubRoomUseCase()
        var viewModel: CommunityThreadRoomViewModel? = makeViewModel(
            useCase, sendTimeout: .milliseconds(20)
        )
        await viewModel?.load()
        viewModel?.draft = "안녕"
        await viewModel?.send()
        let key = try #require(useCase.sentClientMessageIds.first)
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "77", content: "오래된 응답")],
            hasMore: false, nextBefore: nil
        )
        useCase.gatesMessages = true
        viewModel?.apply(.commandAcknowledged(
            threadId: "1", commandId: key, messageId: "77",
            clientMessageId: key, deduplicated: false
        ))
        await waitUntil { useCase.loadMessagesGate != nil }
        let gate = try #require(useCase.loadMessagesGate)
        weak var releasedViewModel = viewModel
        switch action {
        case "event":
            viewModel?.apply(.messageCreated(
                threadId: "1", message: makeMessage(id: "77", content: "최신 이벤트"),
                clientMessageId: key
            ))
        case "leave":
            viewModel?.didLeave = true
        case "retry":
            viewModel?.markFailed(clientMessageId: key)
            let failed = try #require(viewModel?.messages.first)
            await viewModel?.retry(failed)
        default:
            viewModel = nil
            #expect(releasedViewModel == nil)
        }
        gate.resume()
        useCase.loadMessagesGate = nil
        useCase.gatesMessages = false
        for _ in 0..<20 { await Task.yield() }
        if action == "event" {
            #expect(viewModel?.messages.map(\.id) == ["77"])
            #expect(viewModel?.messages.first?.content == "최신 이벤트")
        } else if action != "dispose" {
            #expect(viewModel?.messages.first?.id == key)
        }
    }

    @Test("백필이 먼저 추가한 서버 버블도 ACK 복구로 낙관적 버블과 합친다",
          .timeLimit(.minutes(1)))
    func recoveryMergesBackfilledDuplicate() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, sendTimeout: .milliseconds(20))
        await viewModel.load()
        viewModel.draft = "안녕"
        await viewModel.send()
        let key = try #require(useCase.sentClientMessageIds.first)
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "77")], hasMore: false, nextBefore: nil
        )
        viewModel.apply(.commandAcknowledged(
            threadId: "1", commandId: key, messageId: "77",
            clientMessageId: key, deduplicated: false
        ))
        await viewModel.backfill()
        await waitUntil { viewModel.messages.count == 1 }
        #expect(viewModel.messages.map(\.id) == ["77"])
        #expect(viewModel.messages.first?.deliveryState == .sent)
    }

    @Test("에러 프레임이 오면 해당 낙관적 메시지를 failed 로 바꾼다")
    func marksFailedOnCommandError() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()
        let clientMessageId = try #require(useCase.sentClientMessageIds.first)

        viewModel.applyCommandFailure(RealtimeCommandError(
            commandId: "c-1",
            clientMessageId: clientMessageId,
            status: "400",
            code: "INVALID",
            message: "잘못된 요청",
            retryable: false
        ))

        #expect(viewModel.messages.first?.deliveryState == .failed)
    }

    @Test("서버 금지어 거절은 실패 버블을 제거하고 초안과 안내를 복원한다")
    func removesForbiddenMessageAndRestoresDraft() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        viewModel.draft = "서버에서만 검증하는 표현"
        await viewModel.send()
        let key = try #require(useCase.sentClientMessageIds.first)
        viewModel.markFailed(clientMessageId: key)

        viewModel.applyCommandFailure(RealtimeCommandError(
            commandId: nil, clientMessageId: key.uppercased(), status: "400",
            code: "CHAT-0023", message: "부적절한 표현이 포함되어 있어 메시지를 전송할 수 없어요.",
            retryable: false
        ))

        #expect(viewModel.messages.isEmpty)
        #expect(viewModel.draft == "서버에서만 검증하는 표현")
        #expect(viewModel.composerValidationMessage?.contains("부적절한 표현") == true)
    }

    @Test("늦은 금지어 거절은 새 초안을 덮어쓰지 않는다")
    func forbiddenRejectionPreservesNewDraft() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        viewModel.draft = "서버 검증 대상"
        await viewModel.send()
        let key = try #require(useCase.sentClientMessageIds.first)
        viewModel.draft = "새로 쓰는 내용"
        viewModel.applyCommandFailure(RealtimeCommandError(
            commandId: nil, clientMessageId: key, status: "400",
            code: "CHAT-0023", message: "부적절한 표현이 포함되어 있어 메시지를 전송할 수 없어요.",
            retryable: false
        ))
        #expect(viewModel.messages.isEmpty)
        #expect(viewModel.draft == "새로 쓰는 내용")
        #expect(viewModel.composerValidationMessage != nil)
    }

    @Test("금지어 거절은 답장과 멘션을 복원하고 중복 거절은 무시한다")
    func forbiddenRejectionRestoresAttachmentsOnce() async throws {
        let useCase = StubRoomUseCase()
        let original = makeMessage(id: "10", content: "답장 대상")
        let viewModel = await makeLoadedViewModel(useCase, with: original)
        viewModel.requestReply(original)
        viewModel.draft = "@"
        viewModel.selectMention(ThreadMember(
            id: "7", name: "민수", part: "iOS", profileImageURL: nil, role: .admin
        ))
        viewModel.draft += "서버 검증 대상"
        await viewModel.send()
        let key = try #require(useCase.sentClientMessageIds.first)
        let rejection = RealtimeCommandError(
            commandId: nil, clientMessageId: key, status: "400",
            code: "CHAT-0023", message: "부적절한 표현이 포함되어 있어 메시지를 전송할 수 없어요.",
            retryable: false
        )
        viewModel.applyCommandFailure(rejection)
        #expect(viewModel.replyTarget?.messageId == "10")
        #expect(viewModel.pickedMentions.first?.id == "7")
        #expect(viewModel.pickedMentions.first?.role == .admin)
        #expect(viewModel.messages.map(\.id) == ["10"])
        viewModel.draft = "수정한 내용"
        viewModel.applyCommandFailure(rejection)
        #expect(viewModel.draft == "수정한 내용")
        #expect(viewModel.composerValidationMessage == nil)
    }

    @Test("이미 서버가 확정한 메시지는 늦은 금지어 오류로 제거하지 않는다")
    func forbiddenRejectionDoesNotRemoveConfirmedMessage() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        viewModel.draft = "정상 메시지"
        await viewModel.send()
        let key = try #require(useCase.sentClientMessageIds.first)
        viewModel.messages[0].deliveryState = .sent
        viewModel.applyCommandFailure(RealtimeCommandError(
            commandId: nil, clientMessageId: key, status: "400",
            code: "CHAT-0023", message: "거절", retryable: false
        ))
        #expect(viewModel.messages.first?.deliveryState == .sent)
        #expect(viewModel.draft.isEmpty)
        #expect(viewModel.composerValidationMessage == nil)
    }

    @Test("429 는 안내를 띄우고 전송을 잠근다")
    func locksSendingOnRateLimit() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        viewModel.draft = "안녕"

        #expect(viewModel.canSend)

        viewModel.applyCommandFailure(RealtimeCommandError(
            commandId: nil,
            clientMessageId: nil,
            status: "429",
            code: "RATE_LIMITED",
            message: "너무 빠릅니다",
            retryable: true
        ))

        #expect(viewModel.sendCooldownNotice != nil)
        #expect(viewModel.canSend == false)
    }

    @Test("상한을 넘긴 입력은 전송 자체를 하지 않는다 — 실패 왕복을 만들지 않는다")
    func blocksOverlongDraft() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = String(repeating: "가", count: 2_001)
        await viewModel.send()

        #expect(viewModel.canSend == false)
        #expect(useCase.sentContents.isEmpty)
        #expect(viewModel.messages.isEmpty)
    }

    // MARK: - Image

    /// 인코딩을 거치지 않는 경로라 JPEG 헤더만 있으면 된다.
    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])

    @Test("사진은 sending 버블이 먼저 꽂히고, 올린 fileId 로 IMAGE 를 보낸다")
    func sendsImageAfterUpload() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        await viewModel.sendImages(jpegData: [Self.jpeg])

        let message = try #require(viewModel.messages.first)
        #expect(message.type == .image)
        #expect(message.content.isEmpty)
        #expect(message.files.count == 1)
        #expect(message.deliveryState == .sending)
        #expect(useCase.uploadedImages == [Self.jpeg])
        #expect(useCase.imageSendCalls == [["file-1"]])
        #expect(useCase.sentClientMessageIds.first == message.clientMessageId)
    }

    @Test("업로드가 실패하면 보내지 않고 버블만 failed 로 바꾼다 — 전역 Alert 없음")
    func failedUploadStaysInBubble() async {
        let useCase = StubRoomUseCase()
        useCase.uploadError = AppError.unknown(message: "업로드 실패")
        let errorHandler = ErrorHandler()
        let viewModel = makeViewModel(useCase, errorHandler: errorHandler)
        await viewModel.load()

        await viewModel.sendImages(jpegData: [Self.jpeg])

        #expect(viewModel.messages.first?.deliveryState == .failed)
        #expect(useCase.imageSendCalls.isEmpty)
        #expect(errorHandler.currentError == nil)
    }

    @Test("실패한 사진은 로컬 파일을 다시 올려 같은 clientMessageId 로 보낸다")
    func retriesImageFromLocalFile() async throws {
        let useCase = StubRoomUseCase()
        useCase.uploadError = AppError.unknown(message: "업로드 실패")
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        await viewModel.sendImages(jpegData: [Self.jpeg])
        let failed = try #require(viewModel.messages.first)
        useCase.uploadError = nil
        await viewModel.retry(failed)

        #expect(useCase.uploadedImages == [Self.jpeg, Self.jpeg])
        #expect(useCase.imageSendCalls == [["file-2"]])
        #expect(useCase.sentClientMessageIds == [failed.clientMessageId].compactMap { $0 })
        #expect(useCase.sentContents.isEmpty)
        #expect(viewModel.messages.first?.deliveryState == .sending)
    }

    @Test("사진 선택 상한은 서버가 메시지 한 통에 받는 4장이다")
    func limitsImageSelectionToServerMaximum() {
        #expect(MessageComposer.maxImageSelection == 4)
        #expect(MessageComposer.maxImageSelection == CommunityThreadRoomUseCase.imageMaxCount)
    }

    @Test("고른 사진 4장은 IMAGE 한 통으로 보내고, 상한을 넘긴 사진은 싣지 않는다")
    func sendsUpToFourImagesInOneMessage() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        await viewModel.sendImages(jpegData: Array(repeating: Self.jpeg, count: 5))

        let message = try #require(viewModel.messages.first)
        #expect(viewModel.messages.count == 1)
        #expect(message.files.count == 4)
        #expect(useCase.uploadedImages.count == 4)
        #expect(useCase.imageSendCalls == [["file-1", "file-2", "file-3", "file-4"]])
    }

    @Test("비참여자는 사진도 보내지 않는다")
    func blocksImageAsNonMember() async {
        let useCase = StubRoomUseCase()
        useCase.thread = makeThread(isJoined: false)
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        await viewModel.sendImages(jpegData: [Self.jpeg])

        #expect(viewModel.canAttachImage == false)
        #expect(viewModel.messages.isEmpty)
        #expect(useCase.uploadedImages.isEmpty)
    }

    @Test("고른 사진은 긴 변 2048px 로 줄여 JPEG 으로 다시 인코딩한다")
    func downscalesPickedImage() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 4_000, height: 100)
        let source = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let png = try #require(source.pngData())

        let jpeg = try #require(CommunityThreadRoomViewModel.jpegData(from: png))

        #expect(jpeg.starts(with: [0xFF, 0xD8]))
        #expect(UIImage(data: jpeg)?.size.width == 2_048)
    }

    // MARK: - Reply

    @Test("답장을 걸면 인용 칩이 뜨고, 취소하면 사라진다")
    func togglesReplyTarget() async {
        let useCase = StubRoomUseCase()
        let target = makeMessage(id: "1", content: "오늘 스터디 7시에 시작합니다")
        let viewModel = await makeLoadedViewModel(useCase, with: target)

        viewModel.requestReply(target)

        #expect(viewModel.replyTarget?.messageId == "1")
        #expect(viewModel.replyTarget?.senderName == "정의진")
        #expect(viewModel.replyTarget?.snippet == "오늘 스터디 7시에 시작합니다")

        viewModel.cancelReply()

        #expect(viewModel.replyTarget == nil)
    }

    /// 미확정 버블의 id 는 클라이언트가 만든 UUID 라 `replyToId` 로 쓸 수 없다.
    @Test("서버가 아직 모르는 메시지에는 답장을 걸 수 없다")
    func rejectsReplyToUnconfirmedMessage() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()
        let optimistic = try #require(viewModel.messages.first)

        #expect(viewModel.canReply(optimistic) == false)

        viewModel.requestReply(optimistic)

        #expect(viewModel.replyTarget == nil)
    }

    @Test("답장 전송은 대상 id 를 싣고, 낙관적 버블에도 인용이 남는다")
    func sendsReplyTargetWithMessage() async throws {
        let useCase = StubRoomUseCase()
        let target = makeMessage(id: "1", content: "몇 시에 시작하나요?")
        let viewModel = await makeLoadedViewModel(useCase, with: target)

        viewModel.requestReply(target)
        viewModel.draft = "7시요"
        await viewModel.send()

        let call = try #require(useCase.sendCalls.first)
        #expect(call.replyToId == "1")
        #expect(viewModel.messages.last?.replyTo?.messageId == "1")
        // 한 번 보낸 인용은 다음 메시지까지 따라가지 않는다.
        #expect(viewModel.replyTarget == nil)
    }

    @Test("재전송은 낙관적 버블에 남은 인용·멘션을 그대로 다시 싣는다")
    func retryCarriesReplyAndMentions() async throws {
        let useCase = StubRoomUseCase()
        useCase.members = [makeMember(id: "7", name: "김유엠")]
        let target = makeMessage(id: "1")
        let viewModel = await makeLoadedViewModel(useCase, with: target)

        viewModel.requestReply(target)
        viewModel.draft = "@"
        viewModel.draftDidChange()
        await waitUntil { !viewModel.mentionCandidates.isEmpty }
        viewModel.selectMention(try #require(viewModel.mentionCandidates.first))

        useCase.sendError = AppError.unknown(message: "실패")
        await viewModel.send()

        let failed = try #require(viewModel.messages.last)
        useCase.sendError = nil
        await viewModel.retry(failed)

        let resent = try #require(useCase.sendCalls.last)
        #expect(resent.replyToId == "1")
        #expect(resent.mentionedMemberIds == ["7"])
    }

    /// 아직 안 불러온 과거를 가리키는 인용은 이동할 곳이 없다 — 특정 메시지가 든 페이지를 주는
    /// 서버 API 가 없어 여기서 끊는다.
    @Test("목록에 없는 원본으로는 스크롤하지 않는다")
    func ignoresQuoteScrollToMissingMessage() async {
        let useCase = StubRoomUseCase()
        let viewModel = await makeLoadedViewModel(useCase, with: makeMessage(id: "1"))

        viewModel.scrollToQuoted("999")

        #expect(viewModel.quoteScrollTarget == nil)

        viewModel.scrollToQuoted("1")

        #expect(viewModel.quoteScrollTarget == "1")

        viewModel.clearQuoteScrollTarget()

        #expect(viewModel.quoteScrollTarget == nil)
    }

    // MARK: - Mention

    @Test("@ 뒤 검색어로 참여자를 좁힌다 — 목록은 한 번만 읽는다")
    func filtersMentionCandidates() async {
        let useCase = StubRoomUseCase()
        useCase.members = [
            makeMember(id: "7", name: "김유엠"),
            makeMember(id: "9", name: "박메이커스")
        ]
        let viewModel = await makeLoadedViewModel(useCase, with: makeMessage(id: "1"))

        viewModel.draft = "@"
        viewModel.draftDidChange()
        await waitUntil { !viewModel.mentionCandidates.isEmpty }

        #expect(viewModel.mentionCandidates.count == 2)

        viewModel.draft = "@박"
        viewModel.draftDidChange()

        #expect(viewModel.mentionCandidates.map(\.id) == ["9"])
        #expect(useCase.loadMembersCount == 1)

        // 공백이 들어오면 토큰이 끝난 것으로 보고 오버레이를 닫는다.
        viewModel.draft = "@박메이커스 안녕"
        viewModel.draftDidChange()

        #expect(viewModel.mentionCandidates.isEmpty)
    }

    @Test("후보를 고르면 마지막 @ 토큰이 이름으로 바뀌고 대상에 실린다")
    func insertsSelectedMention() async throws {
        let useCase = StubRoomUseCase()
        useCase.members = [makeMember(id: "7", name: "김유엠")]
        let viewModel = await makeLoadedViewModel(useCase, with: makeMessage(id: "1"))

        viewModel.draft = "안녕 @김"
        viewModel.draftDidChange()
        await waitUntil { !viewModel.mentionCandidates.isEmpty }
        viewModel.selectMention(try #require(viewModel.mentionCandidates.first))

        #expect(viewModel.draft == "안녕 @김유엠 ")
        #expect(viewModel.mentionCandidates.isEmpty)

        viewModel.draft += "확인 부탁해요"
        await viewModel.send()

        let call = try #require(useCase.sendCalls.first)
        #expect(call.mentionedMemberIds == ["7"])
        #expect(viewModel.messages.last?.mentions.map(\.name) == ["김유엠"])
    }

    /// 골랐다가 이름을 지우면 본문에 없는 사람에게 알림만 가는 상태가 된다.
    @Test("본문에서 이름을 지우면 멘션 대상에서도 빠진다")
    func dropsMentionRemovedFromDraft() async throws {
        let useCase = StubRoomUseCase()
        useCase.members = [makeMember(id: "7", name: "김유엠")]
        let viewModel = await makeLoadedViewModel(useCase, with: makeMessage(id: "1"))

        viewModel.draft = "@김"
        viewModel.draftDidChange()
        await waitUntil { !viewModel.mentionCandidates.isEmpty }
        viewModel.selectMention(try #require(viewModel.mentionCandidates.first))

        viewModel.draft = "역시 그냥 보낼게요"
        await viewModel.send()

        let call = try #require(useCase.sendCalls.first)
        #expect(call.mentionedMemberIds.isEmpty)
    }

    @Test("참여자 목록을 못 읽어도 입력은 막지 않는다 — 다음 @ 에서 다시 시도한다")
    func keepsTypingWhenMemberLoadFails() async {
        let useCase = StubRoomUseCase()
        useCase.loadMembersError = AppError.unknown(message: "실패")
        let errorHandler = ErrorHandler()
        let viewModel = await makeLoadedViewModel(
            useCase,
            with: makeMessage(id: "1"),
            errorHandler: errorHandler
        )

        viewModel.draft = "@김"
        viewModel.draftDidChange()
        await waitUntil { useCase.loadMembersCount == 1 }

        #expect(viewModel.mentionCandidates.isEmpty)
        #expect(errorHandler.currentError == nil)

        viewModel.draftDidChange()
        await waitUntil { useCase.loadMembersCount == 2 }

        #expect(useCase.loadMembersCount == 2)
    }

    // MARK: - Reaction

    @Test("반응을 누르면 칩이 즉시 생기고 add 경로로 나간다")
    func addsReactionOptimistically() async throws {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)

        await viewModel.toggleReaction(message, emoji: "👍")

        #expect(viewModel.messages.first?.reactions == [
            ThreadMessageReaction(emoji: "👍", count: "1", reactedByMe: true),
        ])
        #expect(useCase.addedReactions == [
            StubRoomUseCase.ReactionCall(messageId: "5", emoji: "👍"),
        ])
        #expect(useCase.removedReactions.isEmpty)
    }

    @Test("남이 이미 누른 반응에 얹으면 카운트만 오른다")
    func incrementsExistingReaction() async throws {
        let useCase = StubRoomUseCase()
        let message = makeMessage(
            id: "5",
            reactions: [ThreadMessageReaction(emoji: "👍", count: "2", reactedByMe: false)],
            createdAt: 500
        )
        let viewModel = await makeLoadedViewModel(useCase, with: message)

        await viewModel.toggleReaction(message, emoji: "👍")

        #expect(viewModel.messages.first?.reactions == [
            ThreadMessageReaction(emoji: "👍", count: "3", reactedByMe: true),
        ])
    }

    @Test("내가 누른 반응을 다시 누르면 remove 로 나가고 마지막 하나면 칩이 사라진다")
    func removesOwnReaction() async throws {
        let useCase = StubRoomUseCase()
        let message = makeMessage(
            id: "5",
            reactions: [ThreadMessageReaction(emoji: "👍", count: "1", reactedByMe: true)],
            createdAt: 500
        )
        let viewModel = await makeLoadedViewModel(useCase, with: message)

        await viewModel.toggleReaction(message, emoji: "👍")

        #expect(viewModel.messages.first?.reactions.isEmpty == true)
        #expect(useCase.removedReactions == [
            StubRoomUseCase.ReactionCall(messageId: "5", emoji: "👍"),
        ])
        #expect(useCase.addedReactions.isEmpty)
    }

    /// 되돌리기만 하면 사용자는 탭이 먹지 않은 것으로 본다 (#1375).
    @Test("전송에 실패하면 반응을 누르기 전 상태로 되돌리고 전역 Alert 으로 알린다")
    func rollsBackFailedReaction() async throws {
        let useCase = StubRoomUseCase()
        useCase.reactionError = AppError.unknown(message: "notConnected")
        let errorHandler = ErrorHandler()
        let original = [ThreadMessageReaction(emoji: "👍", count: "1", reactedByMe: false)]
        let message = makeMessage(id: "5", reactions: original, createdAt: 500)
        let viewModel = await makeLoadedViewModel(
            useCase,
            with: message,
            errorHandler: errorHandler
        )

        await viewModel.toggleReaction(message, emoji: "👍")

        #expect(viewModel.messages.first?.reactions == original)
        #expect(errorHandler.currentError != nil)
    }

    /// `reaction.changed` 는 배열을 통째로 교체한다. 낙관적 값 위에 더해지지 않아야 한다.
    @Test("낙관적 반영 뒤 reaction.changed 가 와도 카운트가 이중으로 늘지 않는다")
    func serverEventDoesNotDoubleCountReaction() async throws {
        let useCase = StubRoomUseCase()
        let message = makeMessage(
            id: "5",
            reactions: [ThreadMessageReaction(emoji: "👍", count: "1", reactedByMe: false)],
            createdAt: 500
        )
        let viewModel = await makeLoadedViewModel(useCase, with: message)

        await viewModel.toggleReaction(message, emoji: "👍")
        viewModel.apply(.reactionChanged(
            threadId: "1",
            messageId: "5",
            reactions: [ThreadMessageReaction(emoji: "👍", count: "2", reactedByMe: true)]
        ))

        #expect(viewModel.messages.first?.reactions == [
            ThreadMessageReaction(emoji: "👍", count: "2", reactedByMe: true),
        ])
    }

    /// 미확정 버블의 id 는 내가 만든 UUID 다. 그대로 보내면 서버에 없는 messageId 가 나간다.
    @Test("아직 전송 중인 메시지에는 반응을 보내지 않는다")
    func ignoresReactionOnUnsettledMessage() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()
        let optimistic = try #require(viewModel.messages.first)
        await viewModel.toggleReaction(optimistic, emoji: "👍")

        #expect(useCase.addedReactions.isEmpty)
        #expect(viewModel.messages.first?.reactions.isEmpty == true)
    }

    // MARK: - Delete

    @Test("남의 메시지는 지울 수 없고, 내 메시지와 운영진 권한에서는 지울 수 있다")
    func limitsDeleteToOwnMessageOrModerator() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, currentMemberId: "9")
        await viewModel.load()

        #expect(viewModel.canDelete(makeMessage(id: "1", senderId: "9")))
        #expect(viewModel.canDelete(makeMessage(id: "2", senderId: "7")) == false)

        useCase.thread = makeThread(myRole: .owner)
        await viewModel.load()
        #expect(viewModel.canDelete(makeMessage(id: "2", senderId: "7")))

        useCase.thread = makeThread(myRole: .admin)
        await viewModel.load()
        #expect(viewModel.canDelete(makeMessage(id: "2", senderId: "7")))
    }

    @Test("서버가 아직 모르는 메시지와 톰스톤에는 삭제를 걸지 않는다")
    func blocksDeleteForUnsettledOrDeletedMessage() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, currentMemberId: "9")
        await viewModel.load()

        var deleted = makeMessage(id: "2", senderId: "9")
        deleted.deletedAt = Date(timeIntervalSince1970: 600)

        #expect(viewModel.canDelete(
            makeMessage(id: "1", senderId: "9").with(deliveryState: .sending)
        ) == false)
        #expect(viewModel.canDelete(deleted) == false)
    }

    @Test("삭제는 확인 알럿을 거쳐야 실행되고, 톰스톤 전환은 서버 이벤트가 맡는다",
          .timeLimit(.minutes(1)))
    func deletesOnlyAfterConfirmation() async throws {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", senderId: "9", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)

        viewModel.requestDelete(message)
        let confirm = try #require(viewModel.alertPrompt?.positiveBtnAction)
        #expect(useCase.deletedMessageIds.isEmpty)

        confirm()
        await waitUntil { useCase.deletedMessageIds.isEmpty == false }

        #expect(useCase.deletedMessageIds == ["5"])
        // 낙관적 톰스톤을 만들지 않는다 — message.deleted 가 확정한다.
        #expect(viewModel.messages.first?.isDeleted == false)
    }

    @Test("남의 메시지에 삭제를 요청해도 알럿조차 뜨지 않는다")
    func ignoresDeleteRequestWithoutPermission() async {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", senderId: "7", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)

        viewModel.requestDelete(message)

        #expect(viewModel.alertPrompt == nil)
        #expect(useCase.deletedMessageIds.isEmpty)
    }

    @Test("삭제 전송이 실패하면 전역 Alert 으로 알린다", .timeLimit(.minutes(1)))
    func reportsDeleteFailure() async throws {
        let useCase = StubRoomUseCase()
        useCase.deleteError = AppError.unknown(message: "실패")
        let errorHandler = ErrorHandler()
        let message = makeMessage(id: "5", senderId: "9", createdAt: 500)
        let viewModel = await makeLoadedViewModel(
            useCase,
            with: message,
            errorHandler: errorHandler
        )

        viewModel.requestDelete(message)
        let confirm = try #require(viewModel.alertPrompt?.positiveBtnAction)

        confirm()
        await waitUntil { errorHandler.currentError != nil }

        #expect(errorHandler.currentError != nil)
    }

    // MARK: - Edit

    @Test("수정은 서버에 있는 내 TEXT 메시지에만 걸린다")
    func limitsEditToOwnSettledTextMessage() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, currentMemberId: "9")
        await viewModel.load()

        var deleted = makeMessage(id: "4", senderId: "9")
        deleted.deletedAt = Date(timeIntervalSince1970: 600)
        let system = ThreadMessage(
            id: "5",
            threadId: "1",
            senderId: "9",
            senderName: "정의진",
            content: "정의진님이 참여했어요",
            type: .system,
            createdAt: Date(timeIntervalSince1970: 0)
        )

        #expect(viewModel.canEdit(makeMessage(id: "1", senderId: "9")))
        #expect(viewModel.canEdit(makeMessage(id: "2", senderId: "7")) == false)
        #expect(viewModel.canEdit(
            makeMessage(id: "3", senderId: "9").with(deliveryState: .sending)
        ) == false)
        #expect(viewModel.canEdit(deleted) == false)
        #expect(viewModel.canEdit(system) == false)
    }

    @Test("수정을 누르면 원문이 입력창에 채워지고 답장은 걷히며, 취소하면 비워진다")
    func entersAndLeavesEditMode() async {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", content: "원문", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)
        viewModel.requestReply(message)

        viewModel.requestEdit(message)

        #expect(viewModel.editTarget?.id == "5")
        #expect(viewModel.draft == "원문")
        #expect(viewModel.replyTarget == nil)

        viewModel.cancelEdit()

        #expect(viewModel.editTarget == nil)
        #expect(viewModel.draft.isEmpty)
    }

    @Test("수정 중에 답장을 걸면 수정 모드를 빠져나온다")
    func replyLeavesEditMode() async {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", content: "원문", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)
        viewModel.requestEdit(message)

        viewModel.requestReply(message)

        #expect(viewModel.editTarget == nil)
        #expect(viewModel.draft.isEmpty)
        #expect(viewModel.replyTarget?.messageId == "5")
    }

    @Test("수정 모드의 전송은 새 메시지 대신 수정 명령을 보내고 말풍선을 먼저 고친다")
    func submitsEditOptimistically() async throws {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", content: "원문", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)
        viewModel.requestEdit(message)

        viewModel.draft = "  고친 본문 "
        await viewModel.send()

        let call = try #require(useCase.editCalls.first)
        #expect(call.messageId == "5")
        #expect(call.content == "고친 본문")
        // 에러 프레임과 짝짓는 열쇠라 서버 규칙(canonical lowercase UUID)을 따른다.
        #expect(UUID(uuidString: call.commandId) != nil)
        #expect(call.commandId == call.commandId.lowercased())
        #expect(useCase.sentContents.isEmpty)
        #expect(viewModel.messages.count == 1)
        #expect(viewModel.messages.first?.content == "고친 본문")
        #expect(viewModel.messages.first?.isEdited == true)
        #expect(viewModel.editTarget == nil)
        #expect(viewModel.draft.isEmpty)
    }

    /// 서버는 같은 본문을 중복으로 보고 `message.updated` 를 내지 않는다 — 보내면 "(수정됨)" 만 남는다.
    @Test("본문이 그대로면 보내지 않고 수정 모드만 빠져나온다")
    func skipsUnchangedEdit() async {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", content: "원문", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)
        viewModel.requestEdit(message)

        await viewModel.send()

        #expect(useCase.editCalls.isEmpty)
        #expect(viewModel.messages.first?.isEdited == false)
        #expect(viewModel.editTarget == nil)
    }

    @Test("같은 commandId 의 에러 프레임이 오면 원문으로 되돌리고 전역 Alert 으로 알린다")
    func rollsBackEditOnCommandError() async throws {
        let useCase = StubRoomUseCase()
        let errorHandler = ErrorHandler()
        let message = makeMessage(id: "5", content: "원문", createdAt: 500)
        let viewModel = await makeLoadedViewModel(
            useCase,
            with: message,
            errorHandler: errorHandler
        )
        viewModel.requestEdit(message)
        viewModel.draft = "고친 본문"
        await viewModel.send()
        let commandId = try #require(useCase.editCalls.first?.commandId)

        viewModel.applyCommandFailure(RealtimeCommandError(
            commandId: commandId,
            clientMessageId: nil,
            status: "403",
            code: "CHAT_MESSAGE_MUTATION_FORBIDDEN",
            message: "수정할 수 없습니다",
            retryable: false
        ))

        #expect(viewModel.messages.first?.content == "원문")
        #expect(viewModel.messages.first?.isEdited == false)
        #expect(errorHandler.currentError != nil)
    }

    @Test("다른 명령의 에러 프레임이나 ACK 를 받은 수정은 되돌리지 않는다")
    func keepsEditForUnrelatedErrorOrAcknowledged() async throws {
        let useCase = StubRoomUseCase()
        let errorHandler = ErrorHandler()
        let message = makeMessage(id: "5", content: "원문", createdAt: 500)
        let viewModel = await makeLoadedViewModel(
            useCase,
            with: message,
            errorHandler: errorHandler
        )
        viewModel.requestEdit(message)
        viewModel.draft = "고친 본문"
        await viewModel.send()
        let commandId = try #require(useCase.editCalls.first?.commandId)

        viewModel.applyCommandFailure(RealtimeCommandError(
            commandId: "other-command",
            clientMessageId: nil,
            status: "400",
            code: "INVALID",
            message: "잘못된 요청",
            retryable: false
        ))
        viewModel.apply(.commandAcknowledged(
            threadId: "1",
            commandId: commandId,
            messageId: "5",
            clientMessageId: nil,
            deduplicated: false
        ))
        viewModel.applyCommandFailure(RealtimeCommandError(
            commandId: commandId,
            clientMessageId: nil,
            status: "400",
            code: "INVALID",
            message: "잘못된 요청",
            retryable: false
        ))

        #expect(viewModel.messages.first?.content == "고친 본문")
        #expect(errorHandler.currentError == nil)
    }

    @Test("수정 전송이 실패하면 원문으로 되돌리고 전역 Alert 으로 알린다")
    func rollsBackEditOnSendFailure() async {
        let useCase = StubRoomUseCase()
        useCase.editError = AppError.unknown(message: "notConnected")
        let errorHandler = ErrorHandler()
        let message = makeMessage(id: "5", content: "원문", createdAt: 500)
        let viewModel = await makeLoadedViewModel(
            useCase,
            with: message,
            errorHandler: errorHandler
        )
        viewModel.requestEdit(message)
        viewModel.draft = "고친 본문"

        await viewModel.send()

        #expect(viewModel.messages.first?.content == "원문")
        #expect(viewModel.messages.first?.isEdited == false)
        #expect(errorHandler.currentError != nil)
    }

    @Test("message.updated 가 오면 서버 본문과 수정 시각으로 확정한다")
    func confirmsEditWithServerEvent() async {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", content: "원문", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)
        var updated = makeMessage(id: "5", content: "고친 본문", createdAt: 500)
        updated.editedAt = Date(timeIntervalSince1970: 900)

        viewModel.apply(.messageUpdated(threadId: "1", message: updated))

        #expect(viewModel.messages.first?.content == "고친 본문")
        #expect(viewModel.messages.first?.editedAt == Date(timeIntervalSince1970: 900))
    }

    // MARK: - Report

    @Test("신고는 남의 메시지에만 걸리고, 톰스톤·미확정 메시지에는 걸지 않는다")
    func limitsReportToSettledOthersMessage() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, currentMemberId: "9")
        await viewModel.load()

        var deleted = makeMessage(id: "3", senderId: "7")
        deleted.deletedAt = Date(timeIntervalSince1970: 600)

        #expect(viewModel.canReport(makeMessage(id: "1", senderId: "7")))
        #expect(viewModel.canReport(makeMessage(id: "2", senderId: "9")) == false)
        #expect(viewModel.canReport(deleted) == false)
        #expect(viewModel.canReport(
            makeMessage(id: "4", senderId: "7").with(deliveryState: .sending)
        ) == false)
    }

    @Test("사유를 골라 접수하면 시트가 닫히고 완료 안내가 뜬다")
    func submitsReportAndClosesSheet() async {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", senderId: "7", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)

        viewModel.requestReport(message)
        #expect(viewModel.reportTarget?.id == "5")

        await viewModel.submitReport(reason: .spam)

        #expect(useCase.reportCalls == [.init(messageId: "5", reason: .spam)])
        #expect(viewModel.reportTarget == nil)
        #expect(viewModel.reportNotice != nil)
    }

    /// 사유를 다시 고르게 해 놓고 마지막에 거절하면 고른 시간을 통째로 버린다.
    @Test("이미 신고한 메시지는 시트를 열지 않고 안내만 띄운다")
    func blocksDuplicateReport() async {
        let useCase = StubRoomUseCase()
        let message = makeMessage(id: "5", senderId: "7", createdAt: 500)
        let viewModel = await makeLoadedViewModel(useCase, with: message)

        viewModel.requestReport(message)
        await viewModel.submitReport(reason: .abuse)

        viewModel.requestReport(message)

        #expect(viewModel.reportTarget == nil)
        #expect(useCase.reportCalls.count == 1)
        #expect(viewModel.reportNotice != nil)
    }

    /// 고른 사유를 잃지 않고 그 자리에서 다시 누르면 되는 실패라 흐름을 끊지 않는다.
    @Test("접수가 실패하면 시트를 연 채 인라인으로 알리고 전역 Alert 은 띄우지 않는다")
    func keepsSheetOpenOnReportFailure() async {
        let useCase = StubRoomUseCase()
        useCase.reportError = AppError.unknown(message: "실패")
        let errorHandler = ErrorHandler()
        let message = makeMessage(id: "5", senderId: "7", createdAt: 500)
        let viewModel = await makeLoadedViewModel(
            useCase,
            with: message,
            errorHandler: errorHandler
        )

        viewModel.requestReport(message)
        await viewModel.submitReport(reason: .privacy)

        #expect(viewModel.reportTarget?.id == "5")
        #expect(viewModel.reportState.error != nil)
        #expect(errorHandler.currentError == nil)
    }

    // MARK: - Realtime

    @Test("이미 있는 메시지는 다시 넣지 않는다 — 재연결 백필과 실시간 수신이 겹친다")
    func ignoresDuplicateMessage() async {
        let useCase = StubRoomUseCase()
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "5", createdAt: 500)],
            hasMore: false,
            nextBefore: nil
        )
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "5", createdAt: 500),
            clientMessageId: nil
        ))

        #expect(viewModel.messages.map(\.id) == ["5"])
    }

    @Test("다른 스레드 이벤트는 무시한다 — 구독이 유저별이라 남의 스레드도 흘러 들어온다")
    func ignoresOtherThreadEvent() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        let foreign = makeMessage(id: "99", threadId: "2")
        viewModel.apply(.messageCreated(threadId: "2", message: foreign, clientMessageId: nil))

        #expect(viewModel.messages.isEmpty)
    }

    @Test("삭제 이벤트는 항목을 지우지 않고 톰스톤으로 바꾼다")
    func replacesDeletedMessageWithTombstone() async {
        let useCase = StubRoomUseCase()
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "5", createdAt: 500)],
            hasMore: false,
            nextBefore: nil
        )
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        var deleted = makeMessage(id: "5", createdAt: 500)
        deleted.deletedAt = Date(timeIntervalSince1970: 600)
        viewModel.apply(.messageDeleted(threadId: "1", message: deleted))

        #expect(viewModel.messages.count == 1)
        #expect(viewModel.messages.first?.isDeleted == true)
    }

    @Test("스레드 삭제는 참여 종료 화면을 띄우고, 이탈 버튼이 화면을 닫는다", .timeLimit(.minutes(1)))
    func ejectsOnThreadDelete() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.apply(.threadDeleted(threadId: "1", deletedAt: Date()))

        #expect(viewModel.ejectionNotice != nil)
        // 삭제된 스레드에는 확인할 강퇴가 없다 — 리스트가 강퇴 확인을 보내지 않는다.
        #expect(viewModel.isKicked == false)
        #expect(viewModel.shouldDismiss == false)

        viewModel.acknowledgeEjection()

        #expect(viewModel.shouldDismiss)
    }

    /// 강퇴는 리스트가 서버에 확인을 보내야 목록에서 빠진다 (#1682). 삭제(404·410)와 구분한다.
    @Test(
        "진입 조회가 403 이면 강퇴로, 404·410 이면 삭제로 참여를 끝낸다",
        arguments: [(403, true), (404, false), (410, false)]
    )
    func distinguishesKickFromDeletion(statusCode: Int, isKicked: Bool) async {
        let useCase = StubRoomUseCase()
        useCase.loadThreadError = AppError.network(
            .requestFailed(statusCode: statusCode, data: nil)
        )
        let viewModel = makeViewModel(useCase)

        await viewModel.load()

        #expect(viewModel.ejectionNotice != nil)
        #expect(viewModel.isKicked == isKicked)
    }

    @Test("참여 종료 화면은 떠 있던 알림을 걷어 낸다 — 볼 수 없는 방의 선택지다")
    func ejectionClearsPendingAlert() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.requestDelete(makeMessage(id: "5", senderId: "9"))
        #expect(viewModel.alertPrompt != nil)

        viewModel.apply(.threadDeleted(threadId: "1", deletedAt: Date()))

        #expect(viewModel.alertPrompt == nil)
        #expect(viewModel.ejectionNotice != nil)
    }

    @Test("다른 기기에서 내가 나가면 방을 닫지 않고 읽기 전용으로 바꾼다", .timeLimit(.minutes(1)))
    func switchesToReadOnlyWhenILeaveFromAnotherDevice() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        // 나가도 열람은 된다 (#1432). 헤더를 다시 받아 쓰기만 잠근다.
        useCase.thread = makeThread(isJoined: false, memberCount: "2")
        viewModel.apply(.memberLeft(threadId: "1", memberId: "9", memberCount: "2"))
        await waitUntil { useCase.loadThreadCount == 2 && !viewModel.canWrite }

        #expect(viewModel.ejectionNotice == nil)
        #expect(viewModel.shouldDismiss == false)
        #expect(viewModel.header.value?.memberCount == "2")
    }

    @Test("재조회 중 도착한 참여 변경은 다음 폴링 없이 다시 확인한다",
          .timeLimit(.minutes(1)), arguments: [false, true])
    func rechecksMembershipAfterOverlappingEvents(isKicked: Bool) async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        useCase.gatesNextThread = true

        viewModel.apply(.memberKicked(threadId: "1", memberId: "7", memberCount: "3"))
        await waitUntil { useCase.loadThreadGate != nil }
        if isKicked {
            useCase.loadThreadError = AppError.network(.requestFailed(statusCode: 403, data: nil))
            viewModel.apply(.memberKicked(threadId: "1", memberId: "9", memberCount: "2"))
        } else {
            useCase.thread = makeThread(isJoined: false, memberCount: "2")
            viewModel.apply(.memberLeft(threadId: "1", memberId: "9", memberCount: "2"))
        }
        // 첫 응답을 보류한 채 두 번째 이벤트의 검사 태스크를 실행시킨다.
        try? await Task.sleep(for: .milliseconds(20))
        #expect(useCase.loadThreadCount == 2)
        useCase.loadThreadGate?.resume()
        useCase.loadThreadGate = nil

        await waitUntil { !viewModel.canWrite }
        #expect(useCase.loadThreadCount == 3)
        #expect(viewModel.isKicked == isKicked)
        #expect((viewModel.ejectionNotice != nil) == isKicked)
    }

    @Test("남이 나가면 멤버 수만 줄고 방에는 그대로 남는다")
    func staysWhenSomeoneElseLeaves() async {
        let useCase = StubRoomUseCase()
        useCase.thread = makeThread(memberCount: "3")
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.apply(.memberLeft(threadId: "1", memberId: "7", memberCount: "2"))

        #expect(viewModel.ejectionNotice == nil)
        #expect(viewModel.shouldDismiss == false)
        #expect(viewModel.header.value?.memberCount == "2")
    }

    @Test("남이 강퇴당한 이벤트로 내가 방에서 튕기지 않는다", .timeLimit(.minutes(1)))
    func staysWhenSomeoneElseIsKicked() async {
        let useCase = StubRoomUseCase()
        useCase.thread = makeThread(isJoined: true, memberCount: "2")
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        // 유저 단위 팬아웃이라 같은 스레드에 남아 있는 나에게도 그대로 도착한다.
        viewModel.apply(.memberKicked(threadId: "1", memberId: "9", memberCount: "2"))
        await waitUntil { useCase.loadThreadCount == 2 }

        #expect(viewModel.ejectionNotice == nil)
        #expect(viewModel.shouldDismiss == false)
        #expect(viewModel.header.value?.memberCount == "2")
    }

    @Test("재조회가 200 + isJoined:false 면 내보내지 않고 읽기 전용으로 바꾼다",
          .timeLimit(.minutes(1)))
    func switchesToReadOnlyWhenRefetchSaysNotJoined() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        // 강퇴는 403 으로 온다. 200 + 비참여는 나간 상태라 열람은 남는다 (#1432).
        useCase.thread = makeThread(isJoined: false, memberCount: "2")
        viewModel.apply(.memberKicked(threadId: "1", memberId: "9", memberCount: "2"))
        await waitUntil { !viewModel.canWrite }

        #expect(viewModel.ejectionNotice == nil)
        #expect(viewModel.shouldDismiss == false)
    }

    @Test("재조회가 전송 단계에서 실패하면 내보내지 않는다 — 네트워크 한 번에 방을 닫으면 안 된다",
          .timeLimit(.minutes(1)))
    func staysWhenMembershipRecheckCannotReachServer() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        useCase.loadThreadError = AppError.network(.timeout)
        viewModel.apply(.memberKicked(threadId: "1", memberId: "9", memberCount: "2"))
        await waitUntil { useCase.loadThreadCount == 2 }

        #expect(viewModel.ejectionNotice == nil)
        #expect(viewModel.shouldDismiss == false)
    }

    @Test("재조회가 403 으로 거절되면 확정적 비멤버로 보고 내보낸다", .timeLimit(.minutes(1)))
    func ejectsWhenMembershipRecheckIsForbidden() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        useCase.loadThreadError = AppError.network(.requestFailed(statusCode: 403, data: nil))
        viewModel.apply(.memberKicked(threadId: "1", memberId: "9", memberCount: "2"))
        await waitUntil { viewModel.ejectionNotice != nil }

        #expect(viewModel.ejectionNotice != nil)
        #expect(viewModel.isKicked)
    }

    // MARK: - New Message Count

    // 플로팅 카운트 (스펙 #35). 아래 네 개가 표시 조건 전부다 — 하나라도 새면 안 읽은 메시지를
    // 놓치거나, 정작 최하단에 있는데도 안내가 뜬다.

    @Test("위를 읽는 중 도착한 타인 메시지를 센다")
    func countsMessagesArrivedWhileScrolledUp() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.updateNearBottom(false)
        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "10", senderId: "42", createdAt: 1000),
            clientMessageId: nil
        ))
        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "11", senderId: "42", createdAt: 1100),
            clientMessageId: nil
        ))

        #expect(viewModel.newMessageCount == 2)
    }

    @Test("최하단을 보고 있으면 세지 않는다 — 이미 화면에 들어온 메시지다")
    func skipsCountWhileNearBottom() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "10", senderId: "42", createdAt: 1000),
            clientMessageId: nil
        ))

        #expect(viewModel.newMessageCount == 0)
    }

    @Test("내가 보낸 메시지는 세지 않는다")
    func skipsCountForOwnMessage() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.updateNearBottom(false)
        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "10", senderId: "9", createdAt: 1000),
            clientMessageId: nil
        ))

        #expect(viewModel.newMessageCount == 0)
    }

    @Test("최하단으로 돌아오면 카운트를 지운다")
    func clearsCountOnReturnToBottom() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.updateNearBottom(false)
        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "10", senderId: "42", createdAt: 1000),
            clientMessageId: nil
        ))
        #expect(viewModel.newMessageCount == 1)

        viewModel.updateNearBottom(true)

        #expect(viewModel.newMessageCount == 0)
    }

    // MARK: - Reconnect

    @Test("재연결 백필은 멤버십을 먼저 확정하고, 실패해도 전역 Alert 을 띄우지 않는다",
          .timeLimit(.minutes(1)))
    func backfillConfirmsMembershipAndStaysSilent() async {
        let useCase = StubRoomUseCase()
        let errorHandler = ErrorHandler()
        let viewModel = makeViewModel(useCase, errorHandler: errorHandler)
        await viewModel.load()

        useCase.loadMessagesError = AppError.unknown(message: "백필 실패")
        useCase.pendingSignals = [.reconnected]
        await viewModel.observeRealtime()

        #expect(useCase.loadThreadCount == 2)
        #expect(errorHandler.currentError == nil)
    }

    @Test("끊긴 사이에 강퇴당했으면 재연결 시점에 확정해 내보낸다", .timeLimit(.minutes(1)))
    func ejectsWhenKickedWhileDisconnected() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        // 종료성 이벤트는 브로커가 재생하지 않는다 — 재연결 시 REST 로만 알 수 있다.
        useCase.loadThreadError = AppError.network(.requestFailed(statusCode: 403, data: nil))
        useCase.pendingSignals = [.reconnected]
        await viewModel.observeRealtime()

        #expect(viewModel.ejectionNotice != nil)
    }

    @Test("연결된 방에서도 누락된 메시지 변경과 스레드 상태를 최신 페이지로 복구한다",
          .timeLimit(.minutes(1)))
    func reconcilesWhileRealtimeRemainsConnected() async {
        let useCase = StubRoomUseCase()
        useCase.keepsRealtimeOpen = true
        let original = makeMessage(id: "10", createdAt: 10)
        let removed = makeMessage(id: "11", createdAt: 11)
        useCase.pages[nil] = ThreadMessagePage(
            messages: [removed, original], hasMore: false, nextBefore: nil
        )
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        let realtime = Task { await viewModel.observeRealtime() }
        defer { realtime.cancel() }
        await waitUntil { useCase.signalContinuation != nil }

        let latest = makeMessage(id: "13", createdAt: 13)
        useCase.signalContinuation?.yield(.event(.messageCreated(
            threadId: "1", message: latest, clientMessageId: nil
        )))
        await waitUntil { viewModel.messages.last?.id == latest.id }
        var edited = original
        edited.content = "다른 기기에서 수정"
        edited.editedAt = Date(timeIntervalSince1970: 40)
        edited.reactions = [ThreadMessageReaction(emoji: "👍", count: "1", reactedByMe: false)]
        var tombstone = removed
        tombstone.deletedAt = Date(timeIntervalSince1970: 41)
        let missed = makeMessage(id: "12", createdAt: 12)
        useCase.pages[nil] = ThreadMessagePage(
            messages: [latest, missed, tombstone, edited], hasMore: false, nextBefore: nil
        )
        useCase.thread = makeThread(isJoined: false, memberCount: "4")
        useCase.thread.title = "변경된 스레드"

        let reconciliation = Task {
            await viewModel.reconcileVisibleRoom(every: .milliseconds(20))
        }
        #expect(useCase.messageLoadCount == 1)
        await waitUntil { viewModel.messages.count == 4 }
        reconciliation.cancel()
        await reconciliation.value

        #expect(viewModel.messages.map(\.id) == ["10", "11", "12", "13"])
        #expect(viewModel.messages.first == edited)
        #expect(viewModel.messages[1].isDeleted)
        #expect(viewModel.header.value?.title == "변경된 스레드")
        #expect(viewModel.header.value?.memberCount == "4")
        #expect(!viewModel.canWrite)
        #expect(viewModel.ejectionNotice == nil)
        #expect(useCase.sentContents.isEmpty)

        viewModel.apply(.messageCreated(threadId: "1", message: missed, clientMessageId: nil))
        viewModel.apply(.messageCreated(threadId: "1", message: original, clientMessageId: nil))
        #expect(viewModel.messages.map(\.id) == ["10", "11", "12", "13"])
        #expect(viewModel.messages.first == edited)
    }

    @Test("화면 이탈은 대기 중인 최신 조회를 버리고 중복 요청을 보내지 않는다",
          .timeLimit(.minutes(1)))
    func reconciliationDeduplicatesAndDiscardsCancelledResponses() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        useCase.gatesMessages = true
        useCase.pages[nil] = ThreadMessagePage(
            messages: [makeMessage(id: "10")], hasMore: false, nextBefore: nil
        )
        let reconciliation = Task {
            await viewModel.reconcileVisibleRoom(every: .milliseconds(20))
        }
        await waitUntil { useCase.loadMessagesGate != nil }
        await viewModel.backfill()
        #expect(useCase.messageLoadCount == 2)
        #expect(useCase.loadThreadCount == 2)

        reconciliation.cancel()
        useCase.loadMessagesGate?.resume()
        useCase.loadMessagesGate = nil
        await reconciliation.value
        #expect(viewModel.messages.isEmpty)
        #expect(useCase.messageLoadCount == 2)
    }

    @Test("화면 조회가 최신 이벤트를 덮어쓰지 않는다", .timeLimit(.minutes(1)))
    func preservesRealtimeChangesDuringReconciliation() async {
        let useCase = StubRoomUseCase()
        let original = makeMessage(id: "10")
        useCase.pages[nil] = ThreadMessagePage(
            messages: [original], hasMore: false, nextBefore: nil
        )
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        useCase.gatesMessages = true
        let reconciliation = Task { await viewModel.backfill() }
        await waitUntil { useCase.loadMessagesGate != nil }

        var edited = original
        edited.content = "조회 중 수신"
        viewModel.apply(.messageUpdated(threadId: "1", message: edited))
        useCase.loadMessagesGate?.resume()
        useCase.loadMessagesGate = nil
        await reconciliation.value
        #expect(viewModel.messages.first?.content == "조회 중 수신")
    }

    @Test("최신 조회의 강퇴·삭제만 참여 종료로 처리한다", arguments: [403, 404, 410, 503])
    func reconciliationHandlesMembershipStatus(status: Int) async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase)
        await viewModel.load()
        useCase.loadThreadError = AppError.network(.requestFailed(statusCode: status, data: nil))

        await viewModel.backfill()

        #expect(viewModel.canWrite == (status == 503))
        #expect((viewModel.ejectionNotice != nil) == (status != 503))
        #expect(viewModel.isKicked == (status == 403))
        #expect(useCase.sentContents.isEmpty)
    }

    // MARK: - Ownership

    @Test("확정된 메시지의 내 것 판별은 senderId 대조로 한다")
    func identifiesMyMessageBySenderId() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, currentMemberId: "9")

        #expect(viewModel.isMine(makeMessage(id: "1", senderId: "9")))
        #expect(viewModel.isMine(makeMessage(id: "2", senderId: "7")) == false)
    }

    /// 로그인 응답에서 `memberId` 가 비면 저장값이 nil 이 된다. 그때 내 낙관적 메시지가 수신
    /// 버블로 밀리면 재시도 버튼이 사라져 실패한 전송을 되살릴 방법이 없어진다.
    @Test("memberId 를 몰라도 미확정 메시지는 내 것으로 본다 — 재전송 경로를 지키려고")
    func treatsUnsettledMessageAsMineWithoutMemberId() async {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, currentMemberId: nil)
        let sending = makeMessage(id: "1", senderId: "").with(deliveryState: .sending)
        let failed = makeMessage(id: "2", senderId: "").with(deliveryState: .failed)

        #expect(viewModel.isMine(sending))
        #expect(viewModel.isMine(failed))
        #expect(viewModel.isMine(makeMessage(id: "3", senderId: "9")) == false)
    }

    @Test("낙관적 메시지도 내 메시지로 판별된다")
    func identifiesOptimisticMessageAsMine() async throws {
        let useCase = StubRoomUseCase()
        let viewModel = makeViewModel(useCase, currentMemberId: "9")
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()

        let optimistic = try #require(viewModel.messages.first)
        #expect(viewModel.isMine(optimistic))
    }

    // MARK: - Race

    @Test("실패로 확정된 뒤에 에코가 오면 서버 확정이 이긴다")
    func lateEchoOverridesFailedMessage() async throws {
        let useCase = StubRoomUseCase()
        useCase.sendError = AppError.unknown(message: "실패")
        let viewModel = makeViewModel(useCase)
        await viewModel.load()

        viewModel.draft = "안녕"
        await viewModel.send()
        let clientMessageId = try #require(useCase.sentClientMessageIds.first)
        #expect(viewModel.messages.first?.deliveryState == .failed)

        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "77", content: "안녕", clientMessageId: clientMessageId),
            clientMessageId: clientMessageId
        ))

        #expect(viewModel.messages.count == 1)
        #expect(viewModel.messages.first?.deliveryState == .sent)
    }

    @Test("load() 응답을 기다리는 동안 도착한 실시간 메시지를 지우지 않는다",
          .timeLimit(.minutes(1)))
    func loadKeepsMessagesArrivedDuringRequest() async {
        let useCase = GatedRoomUseCase()
        await useCase.enableLoadGate()
        let viewModel = CommunityThreadRoomViewModel(
            threadId: "1",
            useCase: useCase,
            listUseCase: StubThreadListUseCase(),
            errorHandler: ErrorHandler(),
            summarizer: StubSummarizer(),
            currentMemberId: "9",
            sendTimeout: .seconds(15)
        )

        let loading = Task { await viewModel.load() }
        await useCase.waitUntilLoading()
        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "77", createdAt: 700),
            clientMessageId: nil
        ))
        await useCase.releaseLoad()
        await loading.value

        #expect(viewModel.messages.map(\.id) == ["77"])
    }

    @Test("차단 해제 중 이전 조회가 끝나면 최신 메시지를 다시 읽는다")
    func unblockQueuesReloadBehindInflightHistory() async throws {
        let useCase = GatedRoomUseCase()
        let message = makeMessage(id: "10", content: "복원할 본문", senderId: "8")
        var blocked = message
        blocked.isSenderBlocked = true
        await useCase.setLoadedMessages([blocked.redactedForBlocking()])
        await useCase.enableLoadGate()
        let store = MemberBlockStore(
            repository: SharedBlockRepositoryStub(), currentMemberId: "9"
        )
        try await store.refresh()
        try await store.setBlocked(true, memberId: "8")
        let viewModel = CommunityThreadRoomViewModel(
            threadId: "1", useCase: useCase, listUseCase: StubThreadListUseCase(),
            errorHandler: ErrorHandler(), summarizer: StubSummarizer(),
            currentMemberId: "9", blockState: CommunityMemberBlockState(store: store)
        )
        let loading = Task { await viewModel.load() }
        await useCase.waitUntilLoading()
        await viewModel.setMemberBlocked(message, isBlocked: false)
        await useCase.setLoadedMessages([message])
        await useCase.releaseLoad()
        await loading.value
        #expect(await useCase.loadCount == 2)
        #expect(viewModel.messages.first?.content == "복원할 본문")
        #expect(viewModel.messages.first?.isSenderBlocked == false)
    }

    @Test("전송이 끝나기 전에 에코가 오면, 뒤늦은 전송 실패가 sent 를 되돌리지 않는다",
          .timeLimit(.minutes(1)))
    func lateSendFailureDoesNotDowngradeAckedMessage() async throws {
        let useCase = GatedRoomUseCase()
        let viewModel = CommunityThreadRoomViewModel(
            threadId: "1",
            useCase: useCase,
            listUseCase: StubThreadListUseCase(),
            errorHandler: ErrorHandler(),
            summarizer: StubSummarizer(),
            currentMemberId: "9",
            sendTimeout: .seconds(15)
        )
        await viewModel.load()

        viewModel.draft = "안녕"
        let sending = Task { await viewModel.send() }

        await useCase.waitUntilSending()
        let clientMessageId = try #require(viewModel.messages.first?.clientMessageId)

        viewModel.apply(.messageCreated(
            threadId: "1",
            message: makeMessage(id: "77", content: "안녕", clientMessageId: clientMessageId),
            clientMessageId: clientMessageId
        ))
        await useCase.releaseSend(throwing: AppError.unknown(message: "늦은 실패"))
        await sending.value

        #expect(viewModel.messages.count == 1)
        #expect(viewModel.messages.first?.id == "77")
        #expect(viewModel.messages.first?.deliveryState == .sent)
    }

    @Test("요약을 닫은 후 도착한 이전 결과는 다시 노출하지 않는다")
    func dismissInvalidatesInFlightSummary() async {
        let summarizer = GatedSummarizer()
        let viewModel = makeViewModel(StubRoomUseCase(), summarizer: summarizer)
        let request = Task { await viewModel.requestSummary() }
        await summarizer.waitUntilSummarizing()
        viewModel.dismissSummary()
        await summarizer.release()
        await request.value
        #expect(viewModel.summary == .idle)
    }

    // MARK: - Summary

    /// 미읽음 N개짜리 방을 연 상태를 만든다. 히스토리는 진입 전에 쌓여 있던 것으로 본다.
    private func makeRoom(
        unreadCount: String,
        historyCount: Int = 30,
        summarizer: ThreadSummarizing
    ) -> (StubRoomUseCase, CommunityThreadRoomViewModel) {
        let useCase = StubRoomUseCase()
        useCase.thread = makeThread(unreadCount: unreadCount)
        useCase.pages[nil] = ThreadMessagePage(
            // 서버는 최신순으로 준다.
            messages: (1...historyCount).reversed().map {
                makeMessage(id: "\($0)", content: "메시지 \($0)", createdAt: TimeInterval($0))
            },
            hasMore: false,
            nextBefore: nil
        )
        return (useCase, makeViewModel(useCase, summarizer: summarizer))
    }

    @Test("미읽음이 임계치에 못 미치면 요약 배너를 띄우지 않는다")
    func hidesSummaryBannerBelowThreshold() async {
        let (_, viewModel) = makeRoom(unreadCount: "9", summarizer: StubSummarizer())

        await viewModel.load()

        #expect(viewModel.isSummaryBannerVisible == false)
    }

    @Test("미읽음이 임계치를 넘으면 요약 배너를 띄운다")
    func showsSummaryBannerAtThreshold() async {
        let (_, viewModel) = makeRoom(unreadCount: "10", summarizer: StubSummarizer())

        await viewModel.load()

        #expect(viewModel.isSummaryBannerVisible)
        #expect(viewModel.entryUnreadCount == 10)
    }

    /// 미지원 기기에 진입점을 노출하면 눌러도 실패만 보게 된다. 아예 감추는 게 맞다.
    @Test("온디바이스 모델을 못 쓰는 기기에서는 임계치를 넘겨도 배너가 없다")
    func hidesSummaryBannerWhenModelUnavailable() async {
        let (_, viewModel) = makeRoom(
            unreadCount: "50",
            summarizer: StubSummarizer(isAvailable: false)
        )

        await viewModel.load()

        #expect(viewModel.isSummaryBannerVisible == false)
    }

    /// `load()` 는 성공 직후 읽음 워터마크를 올린다. 배너 조건을 헤더에서 매번 다시 읽으면
    /// 그 뒤 재조회 한 번에 미읽음이 0 으로 정정돼 배너가 사라진다.
    @Test("진입 시점 미읽음 수는 이후 스레드 재조회에도 흔들리지 않는다", .timeLimit(.minutes(1)))
    func keepsEntryUnreadCountAfterRefetch() async {
        let (useCase, viewModel) = makeRoom(unreadCount: "24", summarizer: StubSummarizer())
        await viewModel.load()

        // 강퇴 확인 경로가 스레드를 다시 읽어 헤더를 갈아 끼운다 — 그때 미읽음은 이미 0 이다.
        useCase.thread = makeThread(unreadCount: "0")
        viewModel.apply(.memberKicked(threadId: "1", memberId: "7", memberCount: "2"))
        await waitUntil { useCase.loadThreadCount == 2 }

        #expect(viewModel.entryUnreadCount == 24)
        #expect(viewModel.isSummaryBannerVisible)
    }

    @Test("요약에 넘기는 대화는 미읽음 구간으로 잘린다")
    func summarizesOnlyUnreadWindow() async {
        let summarizer = StubSummarizer()
        let (_, viewModel) = makeRoom(
            unreadCount: "12",
            historyCount: 30,
            summarizer: summarizer
        )
        await viewModel.load()

        await viewModel.requestSummary()

        #expect(summarizer.receivedMessages.count == 12)
        #expect(summarizer.receivedMessages.first?.id == "19")
        #expect(summarizer.receivedMessages.last?.id == "30")
    }

    @Test("액션 아이템 주인 힌트로 내가 보낸 메시지의 발신자 이름을 넘긴다")
    func passesCurrentMemberNameHint() async {
        let summarizer = StubSummarizer()
        let (_, viewModel) = makeRoom(unreadCount: "12", summarizer: summarizer)
        await viewModel.load()

        await viewModel.requestSummary()

        // 히스토리의 `senderId` 는 내 memberId 와 같게 만들어져 있다.
        #expect(summarizer.receivedMemberName == "정의진")
    }

    @Test("요약에 성공하면 결과를 담은 loaded 가 된다")
    func loadsSummaryOnSuccess() async throws {
        let summary = ThreadSummary(bullets: ["회비 일정 공지"], actionItems: ["금요일까지 납부"])
        let summarizer = StubSummarizer(result: .success(summary))
        let (_, viewModel) = makeRoom(unreadCount: "12", summarizer: summarizer)
        await viewModel.load()

        await viewModel.requestSummary()

        #expect(viewModel.summary.value == summary)
    }

    /// 요약 실패는 채팅 흐름을 막지 않는다 — 시트 안 인라인이어야 하고 전역 Alert 이면 안 된다.
    @Test("요약에 실패하면 failed 로 남고 전역 Alert 을 띄우지 않는다")
    func failedSummaryStaysInline() async {
        let errorHandler = ErrorHandler()
        let useCase = StubRoomUseCase()
        useCase.thread = makeThread(unreadCount: "12")
        let summarizer = StubSummarizer(result: .failure(ThreadSummaryError.unavailable))
        let viewModel = makeViewModel(
            useCase,
            errorHandler: errorHandler,
            summarizer: summarizer
        )
        await viewModel.load()

        await viewModel.requestSummary()

        #expect(viewModel.summary.error != nil)
        #expect(errorHandler.currentError == nil)
    }

    @Test("시트를 닫으면 결과를 버려 다음 진입에서 다시 요약한다")
    func resetsSummaryOnDismiss() async {
        let (_, viewModel) = makeRoom(unreadCount: "12", summarizer: StubSummarizer())
        await viewModel.load()
        await viewModel.requestSummary()

        viewModel.dismissSummary()

        #expect(viewModel.summary.isIdle)
    }

    @Test("재시도하면 다시 loading 으로 들어갔다가 결과로 끝난다", .timeLimit(.minutes(1)))
    func retryReentersLoading() async {
        let summarizer = GatedSummarizer()
        let (_, viewModel) = makeRoom(unreadCount: "12", summarizer: summarizer)
        await viewModel.load()

        let first = Task { await viewModel.requestSummary() }
        await summarizer.waitUntilSummarizing()
        #expect(viewModel.summary.isLoading)
        await summarizer.release()
        await first.value
        #expect(viewModel.summary.value != nil)

        let retry = Task { await viewModel.retrySummary() }
        await summarizer.waitUntilSummarizing()
        #expect(viewModel.summary.isLoading)
        await summarizer.release()
        await retry.value

        #expect(viewModel.summary.value != nil)
    }

    /// 시트가 뜨는 동안 `.task` 와 재시도 버튼이 겹쳐 들어오면 같은 요약을 두 번 돌린다.
    @Test("요약이 진행 중이면 재요청을 무시한다", .timeLimit(.minutes(1)))
    func ignoresSummaryRequestWhileLoading() async {
        let summarizer = GatedSummarizer()
        let (_, viewModel) = makeRoom(unreadCount: "12", summarizer: summarizer)
        await viewModel.load()

        let first = Task { await viewModel.requestSummary() }
        await summarizer.waitUntilSummarizing()
        await viewModel.requestSummary()
        #expect(viewModel.summary.isLoading)

        await summarizer.release()
        await first.value

        #expect(viewModel.summary.value != nil)
    }

    // MARK: - Thread Menu

    /// 헤더 ⋯ 메뉴가 걸린 방을 만든다. 메뉴 항목은 헤더를 받아야 판정되므로 `load()` 까지 마친다.
    private func makeMenuRoom(
        myRole: ThreadMemberRole = .member,
        isPinned: Bool = false,
        isMuted: Bool = false,
        shareURL: String? = nil,
        summarizer: ThreadSummarizing = StubSummarizer()
    ) async -> (StubThreadListUseCase, CommunityThreadRoomViewModel) {
        let useCase = StubRoomUseCase()
        useCase.thread = makeThread(
            myRole: myRole,
            isPinned: isPinned,
            isMuted: isMuted,
            shareURL: shareURL
        )
        let listUseCase = StubThreadListUseCase()
        let viewModel = makeViewModel(useCase, listUseCase: listUseCase, summarizer: summarizer)
        await viewModel.load()
        return (listUseCase, viewModel)
    }

    @Test("개설자에게는 운영 그룹이 열린다")
    func opensManagementGroupForOwner() async {
        let (_, viewModel) = await makeMenuRoom(myRole: .owner)

        #expect(viewModel.canInvite)
        #expect(viewModel.canEditThread)
        #expect(viewModel.canManageThread)
    }

    /// 위임으로 `ADMIN` 이 된 전 개설자도 서버가 초대를 허용한다 (#1443).
    @Test("관리자에게도 초대와 운영 그룹이 열린다")
    func opensManagementGroupForAdmin() async {
        let (_, viewModel) = await makeMenuRoom(myRole: .admin)

        #expect(viewModel.canInvite)
        #expect(viewModel.canManageThread)
    }

    @Test("일반 참여자에게는 운영 그룹이 통째로 닫힌다")
    func hidesManagementGroupForMember() async {
        let (_, viewModel) = await makeMenuRoom(myRole: .member)

        #expect(viewModel.canInvite == false)
        #expect(viewModel.canEditThread == false)
        #expect(viewModel.canManageThread == false)
    }

    /// 요약 모델을 못 쓰는 기기에서는 항목이 비활성으로 남아야 한다 (완료 조건 6).
    @Test("요약기를 쓸 수 없으면 대화 요약이 비활성이다")
    func disablesSummaryWhenUnavailable() async {
        let (_, viewModel) = await makeMenuRoom(summarizer: StubSummarizer(isAvailable: false))

        #expect(viewModel.canSummarize == false)
    }

    @Test("고정 토글은 먼저 뒤집고 서버에 목표 값을 보낸다")
    func togglesPinOptimistically() async {
        let (listUseCase, viewModel) = await makeMenuRoom()

        await viewModel.togglePin()

        #expect(viewModel.isPinned)
        #expect(listUseCase.pinCalls.map(\.isPinned) == [true])
        #expect(listUseCase.pinCalls.map(\.threadId) == ["1"])
    }

    @Test("고정 토글이 실패하면 원래 값으로 되돌린다")
    func rollsBackPinOnFailure() async {
        let (listUseCase, viewModel) = await makeMenuRoom(isPinned: true)
        listUseCase.commandError = AppError.unknown(message: "실패")

        await viewModel.togglePin()

        #expect(viewModel.isPinned)
    }

    @Test("알림 끄기가 실패하면 원래 값으로 되돌린다")
    func rollsBackMuteOnFailure() async {
        let (listUseCase, viewModel) = await makeMenuRoom()
        listUseCase.commandError = AppError.unknown(message: "실패")

        await viewModel.toggleMute()

        #expect(viewModel.isMuted == false)
        #expect(listUseCase.muteCalls.map(\.isMuted) == [true])
    }

    /// #1131 결정 2 — 개설자는 위임이 먼저다. 리스트 스와이프와 같은 문구로 막는다.
    @Test("개설자의 나가기는 위임 안내로 막힌다")
    func blocksOwnerLeave() async throws {
        let (listUseCase, viewModel) = await makeMenuRoom(myRole: .owner)

        viewModel.confirmLeave()

        let prompt = try #require(viewModel.alertPrompt)
        #expect(prompt.title == "개설자는 바로 나갈 수 없어요")
        // 진행 버튼이 아니라 안내 확인이다 — 취소 버튼도 없다.
        #expect(prompt.positiveBtnTitle == "확인")
        #expect(prompt.negativeBtnTitle == nil)
        #expect(listUseCase.leaveCalls.isEmpty)
    }

    @Test("일반 참여자가 나가기를 확정하면 화면을 접는다", .timeLimit(.minutes(1)))
    func leavesThreadAfterConfirmation() async throws {
        let (listUseCase, viewModel) = await makeMenuRoom()

        viewModel.confirmLeave()
        #expect(listUseCase.leaveCalls.isEmpty)

        let confirm = try #require(viewModel.alertPrompt?.positiveBtnAction)
        confirm()
        await waitUntil { viewModel.didLeave }

        #expect(listUseCase.leaveCalls == ["1"])
    }

    /// 내 `member.left` 도 팬아웃으로 되돌아온다. 그걸 강퇴로 읽으면 리스트로 빠지는 중인 화면에
    /// "다른 기기에서 나갔어요" 가 스쳐 지나간다.
    @Test("내가 나간 뒤 도착한 member.left 는 참여 종료 화면을 띄우지 않는다",
          .timeLimit(.minutes(1)))
    func ignoresOwnLeftEventAfterLeaving() async throws {
        let (_, viewModel) = await makeMenuRoom()

        viewModel.confirmLeave()
        let confirm = try #require(viewModel.alertPrompt?.positiveBtnAction)
        confirm()
        await waitUntil { viewModel.didLeave }

        viewModel.apply(.memberLeft(threadId: "1", memberId: "9", memberCount: "2"))

        #expect(viewModel.ejectionNotice == nil)
    }

    @Test("삭제를 확정하면 스레드를 지우고 화면을 접는다", .timeLimit(.minutes(1)))
    func deletesThreadAfterConfirmation() async throws {
        let (listUseCase, viewModel) = await makeMenuRoom(myRole: .owner)

        viewModel.confirmDeleteThread()
        let confirm = try #require(viewModel.alertPrompt?.positiveBtnAction)
        confirm()
        await waitUntil { viewModel.didLeave }

        #expect(listUseCase.deleteCalls == ["1"])
    }

    @Test("권한이 없으면 삭제 확인창조차 뜨지 않는다")
    func ignoresDeleteWithoutPermission() async {
        let (listUseCase, viewModel) = await makeMenuRoom(myRole: .member)

        viewModel.confirmDeleteThread()

        #expect(viewModel.alertPrompt == nil)
        #expect(listUseCase.deleteCalls.isEmpty)
    }

    @Test("공유 링크는 서버 shareURL 을 우선 쓴다")
    func prefersServerShareURL() async {
        let (_, viewModel) = await makeMenuRoom(shareURL: "https://dev.api.university.neordinary.com/community/threads/1")

        #expect(viewModel.shareLink?.absoluteString ==
            "https://dev.api.university.neordinary.com/community/threads/1")
    }

    @Test("shareURL 이 없으면 HTTPS 공유 링크로 대체한다")
    func fallsBackToHTTPSLink() async {
        let (_, viewModel) = await makeMenuRoom()

        #expect(viewModel.shareLink?.scheme == "https")
        #expect(viewModel.shareLink?.path == "/community/threads/1")
    }

    @Test("공유 미리보기 제목은 링크 대신 스레드 제목을 쓴다")
    func sharePreviewTitleUsesThreadTitle() async {
        let (_, viewModel) = await makeMenuRoom()

        #expect(viewModel.sharePreviewTitle == "스레드")
    }

    @Test("헤더를 못 불러왔으면 공유 미리보기 제목은 기본 문구다")
    func sharePreviewTitleFallsBackWithoutHeader() {
        let viewModel = makeViewModel(StubRoomUseCase())

        #expect(viewModel.sharePreviewTitle == "UMC 스레드")
    }
}

private actor SharedBlockRepositoryStub: MemberBlockRepositoryProtocol {
    private var memberIds: Set<String> = []

    func fetchBlockedMemberIds() async throws -> Set<String> { memberIds }

    func setBlocked(_ blocked: Bool, memberId: String) async throws -> Bool {
        if blocked { memberIds.insert(memberId) } else { memberIds.remove(memberId) }
        return blocked
    }
}

@MainActor
@Suite("Community Analytics")
struct CommunityAnalyticsTests {
    @MainActor
    private final class Recorder {
        var events: [(String, [String: String])] = []
        func record(_ name: String, _ parameters: [String: String]) {
            events.append((name, parameters))
        }
    }

    @Test("방 조회 재시도와 재연결은 진입 수를 부풀리지 않는다")
    func roomViewCountsOnlyFirstSuccessfulLoad() async {
        let useCase = StubRoomUseCase()
        let recorder = Recorder()
        let viewModel = makeRoom(useCase, recorder: recorder)
        useCase.loadThreadError = URLError(.notConnectedToInternet)
        await viewModel.load()
        #expect(recorder.events.isEmpty)
        useCase.loadThreadError = nil
        await viewModel.load()
        await viewModel.load()
        await viewModel.backfill()
        #expect(recorder.events.filter { $0.0 == "community_thread_viewed" }.count == 1)
    }

    @Test("메시지 전송 성공은 로컬 발신의 서버 확정에만 한 번 기록한다")
    func messageCountsOnlyConfirmedLocalSend() async throws {
        let useCase = StubRoomUseCase()
        let recorder = Recorder()
        let viewModel = makeRoom(useCase, recorder: recorder)
        await viewModel.load()
        viewModel.draft = "private message"
        await viewModel.send()
        #expect(recorder.events.allSatisfy { $0.0 != "community_message_sent" })
        let clientId = try #require(useCase.sentClientMessageIds.first)
        let message = makeMessage(id: "100", content: "private message", clientMessageId: clientId)
        let event = CommunityThreadRealtimeEvent.messageCreated(
            threadId: "1", message: message, clientMessageId: clientId
        )
        viewModel.apply(event)
        viewModel.apply(event)
        viewModel.apply(.messageCreated(
            threadId: "1", message: makeMessage(id: "101"), clientMessageId: "other-device"
        ))
        let sent = recorder.events.filter { $0.0 == "community_message_sent" }
        #expect(sent.count == 1)
        #expect(sent.first?.1 == [
            "message_type": "text", "has_reply": "false", "has_mention": "false"
        ])
    }

    @Test("사진 업로드 실패도 전송 시도와 미확정을 한 번씩 기록한다")
    func imageUploadFailureHasAnAttempt() async {
        let useCase = StubRoomUseCase()
        useCase.uploadError = URLError(.notConnectedToInternet)
        let recorder = Recorder()
        let viewModel = makeRoom(useCase, recorder: recorder)
        await viewModel.load()
        await viewModel.sendImages(jpegData: [Data([0xFF, 0xD8])])
        let attempts = recorder.events.filter { $0.0 == "community_message_send_attempted" }
        #expect(attempts.count == 1)
        #expect(attempts.first?.1["message_type"] == "image")
        #expect(recorder.events.filter { $0.0 == "community_message_send_unconfirmed" }.count == 1)
        #expect(recorder.events.allSatisfy { $0.0 != "community_message_sent" })
    }

    private func makeRoom(
        _ useCase: StubRoomUseCase,
        recorder: Recorder
    ) -> CommunityThreadRoomViewModel {
        CommunityThreadRoomViewModel(
            threadId: "1",
            useCase: useCase,
            listUseCase: StubThreadListUseCase(),
            errorHandler: ErrorHandler(),
            summarizer: StubSummarizer(),
            analytics: recorder.record
        )
    }
}
