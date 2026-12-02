//
//  NotificationArchiveViewModelTests.swift
//  HomePresentationTests
//
//  Created by euijjang97 on 11/29/26.
//

import Foundation
import HomeDomain
import Testing
import UMCFoundation
@testable import HomePresentation

@MainActor
struct NotificationArchiveViewModelTests {
    @Test("커서가 겹치는 행을 중복 표시하지 않고 새로고침은 처음부터 읽는다")
    func paginatesAndRefreshes() async {
        let pages = StubArchiveRepository([
            .success(.init(content: [notification("3"), notification("3")], nextCursor: "cursor")),
            .success(.init(content: [notification("3"), notification("2")], nextCursor: nil)),
            .success(.init(content: [notification("4"), notification("3")], nextCursor: "new")),
        ])
        let model = makeModel(pages)

        await model.refresh()
        await model.loadMore()
        #expect(model.notifications.map(\.id) == ["3", "2"])
        #expect(!model.hasNextPage)

        await model.refresh()
        #expect(model.notifications.map(\.id) == ["4", "3"])
        #expect(await pages.cursors == [nil, "cursor", nil])
    }

    @Test("일시 장애는 기존 이력을 두고 인증 실패는 이력을 비운다", arguments: [
        NetworkError.requestFailed(statusCode: 403, data: nil),
        .maxRetryExceeded,
    ])
    func distinguishesFailureAndCache(authFailure: NetworkError) async {
        let pages = StubArchiveRepository([
            .success(.init(content: [notification("1")], nextCursor: "cursor")),
            .failure(.requestFailed(statusCode: 500, data: nil)),
            .failure(authFailure),
            .failure(.requestFailed(statusCode: 404, data: nil)),
        ])
        let model = makeModel(pages)

        await model.refresh()
        await model.loadMore()
        #expect(model.failure == .retryable(cursor: "cursor"))
        #expect(model.notifications.count == 1)

        await model.retry()
        #expect(model.failure == .unauthorized)
        #expect(model.notifications.isEmpty)
        #expect(!model.hasNextPage)

        await model.refresh()
        #expect(model.failure == .unsupported)
        #expect(await pages.cursors == [nil, "cursor", "cursor", nil])
    }

    @Test("이전 세션의 늦은 응답을 폐기하고 새 계정에서 첫 페이지를 읽는다")
    func discardsStaleResponse() async {
        let repository = DeferredArchiveRepository()
        var currentScope = scope(member: "1", revision: 0)
        let model = NotificationArchiveViewModel(
            useCase: FetchNotificationArchiveUseCase(repository: repository),
            currentScope: { currentScope }
        )

        let oldRequest = Task { await model.refresh() }
        await repository.waitUntilRequested(1)
        currentScope = scope(member: "2", revision: 1)
        let newRequest = Task { await model.refresh() }
        await repository.waitUntilRequested(2)
        await repository.finish(2, with: .init(content: [notification("new")], nextCursor: nil))
        await repository.finish(1, with: .init(content: [notification("old")], nextCursor: "old"))
        await oldRequest.value
        await newRequest.value

        #expect(model.notifications.map(\.id) == ["new"])
        #expect(!model.hasNextPage)
        #expect(model.scope == currentScope)
    }

    private func makeModel(_ repository: any NotificationArchiveRepositoryProtocol)
        -> NotificationArchiveViewModel {
        NotificationArchiveViewModel(
            useCase: FetchNotificationArchiveUseCase(repository: repository),
            currentScope: { scope(member: "1", revision: 0) }
        )
    }

    private func scope(member: String, revision: UInt) -> NotificationArchiveViewModel.Scope {
        .init(memberId: member, sessionRevision: revision, serverURL: URL(filePath: "/test"))
    }

    private func notification(_ id: String) -> ArchivedNotification {
        .init(id: id, title: "공지", body: "본문", imageURL: nil, deepLink: nil, createdAt: .now)
    }
}

private actor StubArchiveRepository: NotificationArchiveRepositoryProtocol {
    var cursors: [String?] = []
    private var results: [Result<NotificationArchivePage, NetworkError>]

    init(_ results: [Result<NotificationArchivePage, NetworkError>]) {
        self.results = results
    }

    func fetchPage(cursor: String?) async throws -> NotificationArchivePage {
        cursors.append(cursor)
        return try results.removeFirst().get()
    }
}

private actor DeferredArchiveRepository: NotificationArchiveRepositoryProtocol {
    private var requests: [CheckedContinuation<NotificationArchivePage, Never>] = []
    private var requestedWaiters: [Int: CheckedContinuation<Void, Never>] = [:]

    func fetchPage(cursor: String?) async throws -> NotificationArchivePage {
        await withCheckedContinuation { continuation in
            requests.append(continuation)
            requestedWaiters.removeValue(forKey: requests.count)?.resume()
        }
    }

    func waitUntilRequested(_ count: Int) async {
        guard requests.count < count else { return }
        await withCheckedContinuation { requestedWaiters[count] = $0 }
    }

    func finish(_ number: Int, with page: NotificationArchivePage) {
        requests[number - 1].resume(returning: page)
    }
}
