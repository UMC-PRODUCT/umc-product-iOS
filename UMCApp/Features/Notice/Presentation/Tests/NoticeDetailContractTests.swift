//
//  NoticeDetailContractTests.swift
//  NoticePresentationTests
//
//  Created by euijjang97 on 9/27/26.
//

import CoreDI
import CoreDomain
import Foundation
import NoticeDomain
import Testing
import UMCFoundation
@testable import NoticePresentation

private struct DetailReads: NoticeReadRepositoryProtocol {
    func fetchReadNoticeIDs(memberId: String) throws -> Set<String> { ["1"] }
    func markAsRead(noticeId: String, memberId: String) throws {}
}

private struct DetailGenerationRepository: ChallengerGenRepositoryProtocol {
    func replaceMappings(_ pairs: [(gen: String, gisuId: String)]) throws {}
    func fetchGenGisuIdPairs() throws -> [(gen: String, gisuId: String)] { [] }
}

private struct DetailAuthorization: AuthorizationUseCaseProtocol {
    var permissions: Set<AuthorizationPermissionType>
    var fails: Bool
    func getResourcePermission(
        resourceType: AuthorizationResourceType, resourceId: String
    ) async throws -> ResourcePermission {
        if fails { throw URLError(.notConnectedToInternet) }
        return ResourcePermission(
            resourceType: resourceType, resourceId: resourceId,
            grantedPermissions: permissions
        )
    }
}

private actor DeferredDetailAuthorization: AuthorizationUseCaseProtocol {
    var continuation: CheckedContinuation<ResourcePermission, Never>?

    func getResourcePermission(
        resourceType: AuthorizationResourceType, resourceId: String
    ) async throws -> ResourcePermission {
        await withCheckedContinuation { continuation = $0 }
    }

    func resolve() {
        continuation?.resume(returning: ResourcePermission(
            resourceType: .notice, resourceId: "1", grantedPermissions: [.check, .edit, .delete]
        ))
    }
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct NoticeDetailContractTests {
    private func makeViewModel(
        permissions: Set<AuthorizationPermissionType> = [],
        authorizationFails: Bool = false,
        useCase: NoticeUseCaseProtocol? = nil,
        authorization: DeferredDetailAuthorization? = nil,
        noticeTab: String = "CHALLENGER"
    ) -> NoticeDetailViewModel {
        let container = DIContainer()
        container.register(NoticeReadRepositoryProtocol.self) { DetailReads() }
        container.register(ChallengerGenRepositoryProtocol.self) { DetailGenerationRepository() }
        container.register(UserSessionManager.self) { UserSessionManager() }
        container.register(AuthorizationUseCaseProtocol.self) {
            if let authorization { return authorization }
            return DetailAuthorization(permissions: permissions, fails: authorizationFails)
        }
        if let useCase { container.register(NoticeUseCaseProtocol.self) { useCase } }
        return NoticeDetailViewModel(
            container: container, errorHandler: ErrorHandler(),
            model: detail(noticeTab: noticeTab)
        )
    }

    private func detail(noticeTab: String = "CHALLENGER") -> NoticeDetail {
        NoticeDetail(
            id: "1", generation: "11", scope: .campus, category: .general,
            isMustRead: false, noticeTab: noticeTab, title: "공지", content: "본문",
            authorID: "1", authorName: "작성자", authorImageURL: nil, createdAt: Date(),
            updatedAt: nil,
            targetAudience: TargetAudience(
                generation: "11", scope: .campus, parts: [], schoolId: "99",
                branches: [], schools: []
            ), hasPermission: true, images: [], links: [], vote: nil
        )
    }

    @Test
    func readAcknowledgementDoesNotDuplicateConcurrentOrRepeatedRequests() async {
        let useCase = DelayedDetailUseCase()
        let model = makeViewModel(useCase: useCase)
        var events: [String] = []
        model.trackAnalytics = { event, _ in events.append(event) }
        let first = Task { await model.markAsReadIfNeeded() }
        while useCase.readContinuation == nil { await Task.yield() }
        #expect(await model.markAsReadIfNeeded() == false)
        useCase.readContinuation?.resume()
        #expect(await first.value)
        #expect(await model.markAsReadIfNeeded() == false)
        #expect(useCase.readCallCount == 1)
        // 이미 로컬에 기록된 공지의 재진입은 이벤트를 보내지 않는다.
        #expect(events.isEmpty)
    }

    @Test func previousAccountReadReceiptCannotMarkTheNewSession() async {
        let useCase = DelayedDetailUseCase()
        let model = makeViewModel(useCase: useCase)
        let first = Task { await model.markAsReadIfNeeded() }
        while useCase.readContinuation == nil { await Task.yield() }

        model.userSessionManager.reset()
        #expect(model.visibleNoticeState.value == nil)
        useCase.readContinuation?.resume()
        #expect(await first.value == false)
        #expect(!model.hasMarkedAsRead)

        useCase.readContinuation = nil
        let second = Task { await model.markAsReadIfNeeded() }
        while useCase.readContinuation == nil { await Task.yield() }
        useCase.readContinuation?.resume()
        #expect(await second.value)
        #expect(model.hasMarkedAsRead)
    }

    @Test
    func failedReadAcknowledgementCanRetryWithoutEmittingSuccess() async {
        let useCase = DelayedDetailUseCase()
        useCase.readFails = true
        let model = makeViewModel(useCase: useCase)
        var events: [String] = []
        model.trackAnalytics = { event, _ in events.append(event) }
        #expect(await model.markAsReadIfNeeded() == false)
        #expect(await model.markAsReadIfNeeded() == false)
        #expect(!model.hasMarkedAsRead)
        #expect(useCase.readCallCount == 2)
        #expect(events.isEmpty)
    }

    @Test
    func separateEditDeleteFromManage() async {
        let manager = makeViewModel(permissions: [.write, .manage])
        await manager.fetchNoticePermission()
        #expect(!manager.canEditNotice && !manager.canDeleteNotice)
        let author = makeViewModel(permissions: [.edit, .delete])
        await author.fetchNoticePermission()
        #expect(author.canEditNotice && author.canDeleteNotice)
        let failed = makeViewModel(authorizationFails: true)
        await failed.fetchNoticePermission()
        #expect(!failed.canEditNotice && !failed.canDeleteNotice)
    }

    @Test(arguments: [true, false])
    func serverCheckControlsReadStatusForSameTarget(_ grantsCheck: Bool) async {
        let useCase = DelayedDetailUseCase()
        useCase.detail = detail()
        let model = makeViewModel(
            permissions: grantsCheck ? [.check] : [.read, .manage], useCase: useCase
        )
        await model.fetchNoticeDetail()
        #expect(!model.canViewReadStatus)
        await model.fetchNoticePermission()
        await model.prefetchReadStaticsIfNeeded()
        #expect(model.canViewReadStatus == grantsCheck)
        #expect(useCase.statisticsCalls == (grantsCheck ? 1 : 0))
        #expect(!model.canSendReminders)
        #expect(!model.canEditNotice && !model.canDeleteNotice)
    }

    @Test func checkCannotOpenUnreadableDetail() async {
        let useCase = DelayedDetailUseCase()
        let model = makeViewModel(permissions: [.check], useCase: useCase)
        await model.fetchNoticePermission()
        #expect(!model.canViewReadStatus)
        await model.fetchNoticeDetail()
        await model.prefetchReadStaticsIfNeeded()
        #expect(model.noticeState.value == nil)
        #expect(!model.canViewReadStatus)
        #expect(useCase.statisticsCalls == 0)
    }

    @Test func droppedCheckClearsOnlyReadStatus() async {
        let useCase = DelayedDetailUseCase()
        useCase.detail = detail()
        useCase.statisticsError = NetworkError.requestFailed(statusCode: 403, data: nil)
        let model = makeViewModel(permissions: [.check, .edit], useCase: useCase)
        await model.fetchNoticeDetail()
        await model.fetchNoticePermission()
        model.showReadStatusSheet = true
        await model.prefetchReadStaticsIfNeeded()
        #expect(!model.canViewReadStatus && !model.showReadStatusSheet)
        #expect(model.readStatics == nil)
        #expect(model.noticeState.value?.id == "1")
        #expect(model.canEditNotice)
    }

    @Test func responseFromOldSessionCannotGrantCheckEditOrDelete() async {
        let authorization = DeferredDetailAuthorization()
        let useCase = DelayedDetailUseCase()
        useCase.detail = detail()
        let model = makeViewModel(useCase: useCase, authorization: authorization)
        await model.fetchNoticeDetail()
        let fetch = Task { await model.fetchNoticePermission() }
        while await authorization.continuation == nil { await Task.yield() }
        model.userSessionManager.reset()
        await authorization.resolve()
        await fetch.value
        #expect(!model.canViewReadStatus && !model.canEditNotice && !model.canDeleteNotice)
    }

    @Test(arguments: ["CHALLENGER", "SCHOOL_CORE"])
    func onlyChallengerNoticeCanSendReminders(_ tab: String) async {
        let useCase = DelayedDetailUseCase()
        useCase.detail = detail(noticeTab: tab)
        let model = makeViewModel(permissions: [.check, .edit], useCase: useCase)
        await model.fetchNoticeDetail()
        await model.fetchNoticePermission()
        await model.sendReminderToAllUnreadUsers()
        #expect(useCase.allReminderCalls == (tab == "CHALLENGER" ? 1 : 0))
        #expect(useCase.individualReminderCalls.isEmpty)
        #expect(model.canViewReadStatus)
    }

    @Test func reminderDenialLeavesReadStatusAvailable() async {
        let useCase = DelayedDetailUseCase()
        useCase.detail = detail()
        useCase.allReminderError = NetworkError.requestFailed(statusCode: 403, data: nil)
        let model = makeViewModel(permissions: [.check, .edit], useCase: useCase)
        await model.fetchNoticeDetail()
        await model.fetchNoticePermission()
        await model.sendReminderToAllUnreadUsers()
        #expect(!model.canSendReminders)
        #expect(model.canViewReadStatus)
        #expect(useCase.individualReminderCalls.isEmpty)
    }

    @Test func emptyReminderAudienceRefreshesServerStatisticsAndLists() async {
        let useCase = DelayedDetailUseCase()
        useCase.detail = detail()
        useCase.allReminderError = RepositoryError.serverError(code: "NOTICE-0015", message: nil)
        useCase.servesEmptyStatusPages = true
        let model = makeViewModel(permissions: [.check, .edit], useCase: useCase)
        await model.fetchNoticeDetail()
        await model.fetchNoticePermission()
        await model.sendReminderToAllUnreadUsers()
        #expect(useCase.allReminderCalls == 1)
        #expect(useCase.individualReminderCalls.isEmpty)
        #expect(useCase.statisticsCalls == 1)
        #expect(useCase.statusCalls == ["READ", "UNREAD"])
        #expect(model.readStatusState.value?.unconfirmedUsers.isEmpty == true)
    }

    @Test func dailyLimitDoesNotFallBackToIndividualReminder() async {
        let useCase = DelayedDetailUseCase()
        useCase.detail = detail()
        let model = makeViewModel(permissions: [.check, .edit], useCase: useCase)
        await model.fetchNoticeDetail()
        await model.fetchNoticePermission()

        await model.sendReminderToAllUnreadUsers()
        #expect(model.reminderPrompt?.title == "재알림 요청 완료")
        useCase.allReminderError = RepositoryError.serverError(code: "NOTICE-0014", message: nil)
        await model.sendReminderToAllUnreadUsers()
        #expect(model.reminderPrompt?.title == "전체 재알림은 오늘 이미 요청했어요")
        #expect(useCase.individualReminderCalls.isEmpty)
        await model.sendReminder(targetIds: ["2"])
        #expect(useCase.individualReminderCalls == [["2"]])
        useCase.allReminderError = nil
        await model.sendReminderToAllUnreadUsers()
        #expect(useCase.allReminderCalls == 3)
        #expect(model.reminderPrompt?.title == "재알림 요청 완료")
    }

    @Test
    func bothTabsCanPaginateWithReversedResponses() async {
        let useCase = DelayedDetailUseCase()
        useCase.detail = detail()
        let model = makeViewModel(permissions: [.check], useCase: useCase)
        await model.fetchNoticeDetail()
        await model.fetchNoticePermission()
        let user = ReadStatusUser(
            id: "1", name: "이름", nickName: "별명", part: "IOS", branch: "", campus: "",
            profileImageURL: nil, isRead: true
        )
        model.readStatusState = .loaded(NoticeReadStatus(
            noticeId: "1", confirmedUsers: [user], unconfirmedUsers: [user]
        ))
        model.hasNextReadPage = true
        model.hasNextUnreadPage = true
        model.readNextCursor = 1
        model.unreadNextCursor = 99
        let readTask = Task { await model.loadMoreReadStatusIfNeeded(currentItem: user) }
        while useCase.continuations["READ"] == nil { await Task.yield() }
        model.switchReadTab(to: .unconfirmed)
        let unreadTask = Task { await model.loadMoreReadStatusIfNeeded(currentItem: user) }
        while useCase.continuations["UNREAD"] == nil { await Task.yield() }
        useCase.continuations["UNREAD"]?.resume(returning: NoticeReadStatusPage(
            users: [user], nextCursor: "100", hasNext: true
        ))
        await unreadTask.value
        useCase.continuations["READ"]?.resume(returning: NoticeReadStatusPage(
            users: [user], nextCursor: "2", hasNext: true
        ))
        await readTask.value
        #expect(model.readStatusState.value?.confirmedUsers.count == 2)
        #expect(model.readStatusState.value?.unconfirmedUsers.count == 2)
        #expect(model.readNextCursor == 2)
        #expect(model.unreadNextCursor == 100)
    }

    @Test(arguments: [false, true], [false, true])
    func delayedPageKeepsItsTabAndIgnoresRefresh(_ reset: Bool, _ reverse: Bool) async {
        let useCase = DelayedDetailUseCase()
        useCase.detail = detail()
        let model = makeViewModel(permissions: [.check], useCase: useCase)
        await model.fetchNoticeDetail()
        await model.fetchNoticePermission()
        let user = ReadStatusUser(
            id: "1", name: "이름", nickName: "별명", part: "IOS", branch: "", campus: "",
            profileImageURL: nil, isRead: true
        )
        model.readStatusState = .loaded(NoticeReadStatus(
            noticeId: "1", confirmedUsers: reverse ? [] : [user],
            unconfirmedUsers: reverse ? [user] : []
        ))
        model.selectedReadTab = reverse ? .unconfirmed : .confirmed
        model.hasNextReadPage = true
        model.hasNextUnreadPage = true
        model.readNextCursor = 1
        model.unreadNextCursor = 99
        let task = Task { await model.loadMoreReadStatusIfNeeded(currentItem: user) }
        while useCase.continuation == nil { await Task.yield() }
        model.switchReadTab(to: reverse ? .confirmed : .unconfirmed)
        if reset {
            useCase.servesEmptyStatusPages = true
            await model.fetchReadStatus()
        }
        useCase.continuation?.resume(returning: NoticeReadStatusPage(
            users: [user], nextCursor: "2", hasNext: true
        ))
        await task.value
        let status = model.readStatusState.value
        #expect((reverse ? status?.unconfirmedUsers : status?.confirmedUsers)?.count
            == (reset ? 0 : 2))
        #expect((reverse ? status?.confirmedUsers : status?.unconfirmedUsers)?.isEmpty == true)
        #expect(model.readNextCursor == (reset ? nil : (reverse ? 1 : 2)))
        #expect(model.unreadNextCursor == (reset ? nil : (reverse ? 2 : 99)))
    }
}

/// 테스트가 `@MainActor`에서 대역의 상태를 기다리며 읽으므로, 대역도 메인 액터에 묶어
/// 비동기 메서드가 같은 상태를 백그라운드 스레드에서 쓰지 않게 한다.
@MainActor
private final class DelayedDetailUseCase: NoticeUseCaseProtocol {
    var readContinuation: CheckedContinuation<Void, Never>?
    var readCallCount = 0
    var readFails = false
    var detail: NoticeDetail?
    var statisticsCalls = 0
    var statisticsError: Error?
    var allReminderCalls = 0
    var allReminderError: Error?
    var individualReminderCalls: [[String]] = []
    var servesEmptyStatusPages = false
    var statusCalls: [String] = []
    var continuations: [String: CheckedContinuation<NoticeReadStatusPage, Never>] = [:]
    var continuation: CheckedContinuation<NoticeReadStatusPage, Never>? {
        continuations.values.first
    }
    func uploadNoticeAttachmentImage(imageData: Data, fileName: String?) async throws -> String {
        fatalError("Unexpected call")
    }

    func createNotice(
        title: String,
        content: String,
        shouldNotify: Bool,
        targetInfo: NoticeTargetInfo,
        links: [String],
        imageIds: [String]
    ) async throws -> NoticeDetail {
        fatalError("Unexpected call")
    }

    func addVote(
        noticeId: String,
        title: String,
        isAnonymous: Bool,
        allowMultipleChoice: Bool,
        startsAt: Date,
        endsAtExclusive: Date,
        options: [String]
    ) async throws -> String {
        fatalError("Unexpected call")
    }

    func addLink(noticeId: String, links: [String]) async throws -> NoticeItemModel {
        fatalError("Unexpected call")
    }

    func addImage(noticeId: String, imageIds: [String]) async throws -> NoticeItemModel {
        fatalError("Unexpected call")
    }

    func readNotice(noticeId: String) async throws {
        readCallCount += 1
        if readFails { throw URLError(.notConnectedToInternet) }
        await withCheckedContinuation { readContinuation = $0 }
    }

    func submitVoteResponse(noticeId: String, optionIds: [String]) async throws {
        fatalError("Unexpected call")
    }

    func updateVoteResponse(noticeId: String, optionIds: [String]) async throws {
        fatalError("Unexpected call")
    }

    func sendReminderToAllUnread(noticeId: String) async throws {
        allReminderCalls += 1
        if let allReminderError { throw allReminderError }
    }

    func sendReminder(noticeId: String, targetIds: [String]) async throws {
        individualReminderCalls.append(targetIds)
    }

    func updateNotice(
        noticeId: String,
        title: String,
        content: String
    ) async throws -> NoticeDetail {
        fatalError("Unexpected call")
    }

    func updateLinks(
        noticeId: String,
        links: [String]
    ) async throws -> NoticeDetail {
        fatalError("Unexpected call")
    }

    func updateImages(
        noticeId: String,
        imageIds: [String]
    ) async throws -> NoticeDetail {
        fatalError("Unexpected call")
    }

    func getAllNotices(request: NoticeListRequest) async throws -> NoticePage {
        fatalError("Unexpected call")
    }

    func getDetailNotice(noticeId: String) async throws -> NoticeDetail {
        guard let detail else { throw NetworkError.requestFailed(statusCode: 403, data: nil) }
        return detail
    }

    func getReadStatics(noticeId: String) async throws -> NoticeReadStatics {
        statisticsCalls += 1
        if let statisticsError { throw statisticsError }
        return NoticeReadStatics(totalCount: "0", readCount: "0", unreadCount: "0", readRate: "0")
    }

    func getReadStatusList(
        noticeId: String,
        cursorId: String,
        filterType: String,
        organizationIds: [String],
        status: String
    ) async throws -> NoticeReadStatusPage {
        statusCalls.append(status)
        if servesEmptyStatusPages {
            return NoticeReadStatusPage(users: [], nextCursor: "", hasNext: false)
        }
        return await withCheckedContinuation { continuations[status] = $0 }
    }

    func searchNotice(
        keyword: String,
        request: NoticeListRequest
    ) async throws -> NoticePage {
        fatalError("Unexpected call")
    }

    func deleteNotice(noticeId: String) async throws {
        fatalError("Unexpected call")
    }

    func deleteVote(noticeId: String) async throws {
        fatalError("Unexpected call")
    }
}
