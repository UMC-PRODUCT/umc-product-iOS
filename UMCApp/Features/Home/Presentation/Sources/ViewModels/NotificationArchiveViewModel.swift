//
//  NotificationArchiveViewModel.swift
//  HomePresentation
//
//  Created by euijjang97 on 11/29/26.
//

import Foundation
import HomeDomain
import UMCFoundation

@MainActor
@Observable
final class NotificationArchiveViewModel {
    struct Scope: Hashable {
        let memberId: String
        let sessionRevision: UInt
        let serverURL: URL
    }

    enum Failure: Equatable {
        case unsupported
        case unauthorized
        case retryable(cursor: String?)
    }

    private let useCase: FetchNotificationArchiveUseCase
    private let currentScope: () -> Scope?

    private(set) var scope: Scope?
    private(set) var notifications: [ArchivedNotification] = []
    private(set) var failure: Failure?
    private(set) var hasLoaded = false

    private var visitedCursors: Set<String> = []
    private var nextCursor: String?
    private var requestID: UUID?
    private var isRefreshing = false

    var isLoading: Bool { requestID != nil }
    var hasNextPage: Bool { nextCursor != nil }

    init(useCase: FetchNotificationArchiveUseCase, currentScope: @escaping () -> Scope?) {
        self.useCase = useCase
        self.currentScope = currentScope
    }

    func refresh() async {
        let current = currentScope()
        if scope != current {
            reset()
            scope = current
        }
        guard let current, !isRefreshing else { return }

        await fetch(cursor: nil, scope: current)
    }

    func loadMore() async {
        guard let scope, scope == currentScope(), let nextCursor, !isLoading else { return }
        await fetch(cursor: nextCursor, scope: scope)
    }

    func retry() async {
        if case .retryable(let cursor) = failure, cursor != nil {
            await loadMore()
        } else {
            await refresh()
        }
    }

    private func fetch(cursor: String?, scope: Scope) async {
        let id = UUID()
        requestID = id
        isRefreshing = cursor == nil
        defer {
            if requestID == id {
                requestID = nil
                isRefreshing = false
            }
        }

        do {
            let page = try await useCase.execute(cursor: cursor)
            guard !Task.isCancelled, isCurrent(id, scope: scope) else { return }

            if let cursor {
                visitedCursors.insert(cursor)
            } else {
                notifications = []
                visitedCursors = []
            }

            var seen = Set(notifications.map(\.id))
            notifications += page.content.filter { seen.insert($0.id).inserted }
            nextCursor = page.nextCursor.flatMap {
                visitedCursors.contains($0) ? nil : $0
            }
            hasLoaded = true
            failure = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled,
                  isCurrent(id, scope: scope) else { return }
            applyFailure(error, cursor: cursor)
        }
    }

    private func isCurrent(_ id: UUID, scope: Scope) -> Bool {
        guard requestID == id else { return false }
        guard scope == currentScope() else {
            reset()
            self.scope = nil
            return false
        }
        return true
    }

    private func applyFailure(_ error: Error, cursor: String?) {
        switch error as? NetworkError {
        case .unauthorized, .tokenRefreshFailed, .noRefreshToken, .maxRetryExceeded,
             .requestFailed(401, _), .requestFailed(403, _):
            reset()
            failure = .unauthorized
        case .requestFailed(let status, _) where cursor == nil && (status == 404 || status == 405):
            reset()
            failure = .unsupported
        default:
            failure = .retryable(cursor: cursor)
        }
    }

    private func reset() {
        requestID = nil
        isRefreshing = false
        notifications = []
        visitedCursors = []
        nextCursor = nil
        failure = nil
        hasLoaded = false
    }
}
