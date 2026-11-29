//
//  NoticeDetailViewModel+ReadStatus.swift
//  NoticePresentation
//
//  Created by 이예지 on 5/30/26.
//

import Foundation
import UMCFoundation
import NoticeDomain

extension NoticeDetailViewModel {

    // MARK: - Read Status Actions

    /// 공지 열람 현황 Sheet 표시
    @MainActor
    public func openReadStatusSheet() {
        guard canViewReadStatus else { return }
        showReadStatusSheet = true
        if readStatusState.isIdle {
            Task { await fetchReadStatus() }
        }
    }

    /// 공지 상세 진입 시 통계(read-statics)만 선조회합니다.
    ///
    /// 하단 수신 확인 카드의 숫자/비율을 먼저 안정적으로 노출하고,
    /// 상세 목록(read-status)은 시트 진입 시점에만 로드합니다.
    @MainActor
    public func prefetchReadStaticsIfNeeded(forceReload: Bool = false) async {
        guard canViewReadStatus, !isReadStaticsLoading else { return }
        guard forceReload || !hasPrefetchedReadStatics else { return }
        let revision = readStatusRevision

        isReadStaticsLoading = true
        defer {
            if revision == readStatusRevision { isReadStaticsLoading = false }
        }
        do {
            let statistics = try await noticeUseCase.getReadStatics(noticeId: noticeID)
            guard isCurrentReadStatusRequest(revision) else { return }
            readStatics = statistics
            hasPrefetchedReadStatics = true
        } catch {
            guard isCurrentReadStatusRequest(revision),
                  !handleReadStatusDenial(error) else { return }
            errorHandler.handle(
                error,
                context: ErrorContext(feature: "Notice", action: "prefetchReadStaticsIfNeeded")
            )
        }
    }

    /// 공지 열람 현황 데이터 로드 (통계 + 상세)
    @MainActor
    public func fetchReadStatus(showLoadingState: Bool = true) async {
        guard canViewReadStatus else { return }
        if showLoadingState {
            readStatusState = .loading
        }

        resetReadStatusPagination()
        let revision = readStatusRevision
        do {
            if readStatics == nil {
                isReadStaticsLoading = true
                let statistics = try await noticeUseCase.getReadStatics(noticeId: noticeID)
                guard isCurrentReadStatusRequest(revision) else { return }
                readStatics = statistics
                hasPrefetchedReadStatics = true
                isReadStaticsLoading = false
            }

            let confirmedResponse = try await fetchReadStatusPage(cursorId: 0, status: .confirmed)
            guard isCurrentReadStatusRequest(revision) else { return }
            let unconfirmedResponse = try await fetchReadStatusPage(cursorId: 0, status: .unconfirmed)
            guard isCurrentReadStatusRequest(revision) else { return }

            let confirmedUsers = confirmedResponse.users
            let unconfirmedUsers = unconfirmedResponse.users
            
            readNextCursor = parseCursor(confirmedResponse.nextCursor)
            unreadNextCursor = parseCursor(unconfirmedResponse.nextCursor)
            hasNextReadPage = confirmedResponse.hasNext
            hasNextUnreadPage = unconfirmedResponse.hasNext

            readStatusState = .loaded(
                NoticeReadStatus(
                    noticeId: noticeID,
                    confirmedUsers: confirmedUsers,
                    unconfirmedUsers: unconfirmedUsers
                )
            )

        } catch {
            guard isCurrentReadStatusRequest(revision),
                  !handleReadStatusDenial(error) else { return }
            isReadStaticsLoading = false
            hasPrefetchedReadStatics = false
            readStatics = nil
            if let domainError = error as? DomainError {
                readStatusState = .failed(.domain(domainError))
            } else {
                readStatusState = .failed(AppError.from(error))
            }
            errorHandler.handle(
                error,
                context: ErrorContext(feature: "Notice", action: "fetchReadStatus")
            )
        }
    }

    /// 실패 화면에서 재시도 버튼을 눌렀을 때 호출됩니다.
    @MainActor
    public func retryFetchReadStatus() async {
        guard !isRetryingReadStatus else { return }
        isRetryingReadStatus = true
        defer { isRetryingReadStatus = false }
        await fetchReadStatus(showLoadingState: false)
    }

    /// 현재 선택된 탭 목록에서 특정 아이템이 하단에 도달했는지 확인하고 다음 페이지를 로드합니다.
    ///
    /// 무한 스크롤 방식으로 리스트 끝 근처 아이템이 표시될 때 자동 호출됩니다.
    @MainActor
    public func loadMoreReadStatusIfNeeded(currentItem: ReadStatusUser) async {
        guard canViewReadStatus, let current = readStatusState.value else { return }
        let requestedTab = selectedReadTab
        guard !loadingReadStatusTabs.contains(requestedTab) else { return }
        let revision = readStatusRevision
        let currentUsers = requestedTab == .confirmed
            ? current.confirmedUsers
            : current.unconfirmedUsers
        guard shouldLoadMore(currentItem: currentItem, in: currentUsers) else { return }

        // 탭별 다음 페이지 존재 여부 및 커서 유효성 확인
        switch requestedTab {
        case .confirmed:
            guard hasNextReadPage else { return }
            guard readNextCursor != nil else { return }
        case .unconfirmed:
            guard hasNextUnreadPage else { return }
            guard unreadNextCursor != nil else { return }
        }

        loadingReadStatusTabs.insert(requestedTab)
        defer {
            if revision == readStatusRevision { loadingReadStatusTabs.remove(requestedTab) }
        }

        do {
            let response = try await fetchReadStatusPage(
                cursorId: requestedTab == .confirmed ? (readNextCursor ?? 0) : (unreadNextCursor ?? 0),
                status: requestedTab
            )

            guard isCurrentReadStatusRequest(revision),
                  var current = readStatusState.value else { return }
            let appendedUsers = response.users

            switch requestedTab {
            case .confirmed:
                let merged = current.confirmedUsers + appendedUsers
                current = NoticeReadStatus(
                    noticeId: current.noticeId,
                    confirmedUsers: merged,
                    unconfirmedUsers: current.unconfirmedUsers
                )
                readNextCursor = parseCursor(response.nextCursor)
                hasNextReadPage = response.hasNext
            case .unconfirmed:
                let merged = current.unconfirmedUsers + appendedUsers
                current = NoticeReadStatus(
                    noticeId: current.noticeId,
                    confirmedUsers: current.confirmedUsers,
                    unconfirmedUsers: merged
                )
                unreadNextCursor = parseCursor(response.nextCursor)
                hasNextUnreadPage = response.hasNext
            }

            readStatusState = .loaded(current)
        } catch {
            guard isCurrentReadStatusRequest(revision),
                  !handleReadStatusDenial(error) else { return }
            errorHandler.handle(
                error,
                context: ErrorContext(feature: "Notice", action: "loadMoreReadStatusIfNeeded")
            )
        }
    }

    /// 탭 전환
    public func switchReadTab(to tab: ReadStatusTab) {
        selectedReadTab = tab
    }

    // MARK: - Read Status Helper

    /// 읽음/안읽음 상세 목록 페이지를 조회합니다.
    private func fetchReadStatusPage(
        cursorId: Int,
        status: ReadStatusTab
    ) async throws -> NoticeReadStatusPage {
        try await noticeUseCase.getReadStatusList(
            noticeId: noticeID,
            cursorId: String(cursorId),
            filterType: "ALL",
            organizationIds: [],
            status: status == .confirmed ? "READ" : "UNREAD"
        )
    }

    /// 커서 페이지네이션 상태를 초기화합니다.
    private func resetReadStatusPagination() {
        readStatusRevision += 1
        isReadStaticsLoading = false
        readNextCursor = nil
        unreadNextCursor = nil
        hasNextReadPage = false
        hasNextUnreadPage = false
        loadingReadStatusTabs.removeAll()
    }

    func clearReadStatus() {
        resetReadStatusPagination()
        showReadStatusSheet = false
        readStatusState = .idle
        readStatics = nil
        hasPrefetchedReadStatics = false
    }

    private func isCurrentReadStatusRequest(_ revision: Int) -> Bool {
        revision == readStatusRevision && canViewReadStatus && !Task.isCancelled
    }

    private func handleReadStatusDenial(_ error: Error) -> Bool {
        guard case .network(.requestFailed(statusCode: 403, data: _)) = AppError.from(error) else {
            return false
        }
        readStatusDenied = true
        clearReadStatus()
        return true
    }

    /// 무한 스크롤 트리거 여부를 판단합니다.
    public func shouldLoadMore(currentItem: ReadStatusUser, in users: [ReadStatusUser]) -> Bool {
        guard let currentIndex = users.firstIndex(where: { $0.id == currentItem.id }) else {
            return false
        }
        let thresholdIndex = max(users.count - 3, 0)
        return currentIndex >= thresholdIndex
    }

    /// 문자열 커서를 Int로 변환합니다.
    public func parseCursor(_ value: String) -> Int? {
        guard !value.isEmpty else { return nil }
        return Int(value)
    }
}
