//
//  NoticeDetailViewModel+NoticeActions.swift
//  NoticePresentation
//
//  Created by 이예지 on 5/30/26.
//

import Foundation
import CoreDomain
import UMCFoundation
import MyPageDomain
import NoticeDomain

extension NoticeDetailViewModel {

    // MARK: - Notice Actions

    /// 공지사항 상세 조회 (최신 데이터 fetch)
    @MainActor
    public func fetchNoticeDetail() async {
        let session = sessionContext
        let requestID = UUID()
        detailRequestID = requestID
        detailSession = nil
        isDetailPreparedForEdit = false
        if noticeContentSession != session {
            noticeState = .loading
            noticeContentSession = session
            authorDisplayName = ""
            authorProfileSummary = nil
            hasResolvedAuthorProfile = false
            isAuthorProfileLoading = false
            isVoteLoading = true
            readReceiptSession = nil
            clearReadStatus()
        } else if noticeState.isIdle {
            noticeState = .loading
        }
        defer {
            if session == sessionContext, requestID == detailRequestID {
                isVoteLoading = false
            }
        }

        do {
            let noticeDetail = try await noticeUseCase.getDetailNotice(noticeId: noticeID)
            guard session == sessionContext, requestID == detailRequestID,
                  !Task.isCancelled else { return }
            let mergedDetail = Self.mergeFetchedNoticeDetail(
                fetched: noticeDetail,
                fallback: noticeState.value
            )
            let normalizedDetail = normalizeTargetGenerationIfNeeded(in: mergedDetail)
            noticeState = .loaded(normalizedDetail)
            detailSession = session
            refreshAuthorDisplayName(for: normalizedDetail)
            await fetchAuthorProfileIfNeeded(for: normalizedDetail)
            guard session == sessionContext, requestID == detailRequestID,
                  !Task.isCancelled else { return }
            isDetailPreparedForEdit = true
        } catch {
            guard session == sessionContext, requestID == detailRequestID,
                  !Task.isCancelled else { return }
            if let domainError = error as? DomainError {
                noticeState = .failed(.domain(domainError))
            } else {
                noticeState = .failed(AppError.from(error))
            }
            clearReadStatus()
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "fetchNoticeDetail",
                    retryAction: { [weak self] in
                        Task { await self?.fetchNoticeDetail() }
                    }
                )
            )
        }
    }

    /// 공지 작성자의 멤버 프로필을 조회해 이름/닉네임/기수/역할 표시용 상태를 갱신합니다.
    @MainActor
    public func fetchAuthorProfileIfNeeded(for detail: NoticeDetail) async {
        let session = sessionContext
        let requestID = detailRequestID
        hasResolvedAuthorProfile = false

        guard let rawMemberId = detail.authorMemberId,
              let memberId = Int(rawMemberId) else {
            isAuthorProfileLoading = false
            authorProfileSummary = nil
            hasResolvedAuthorProfile = true
            return
        }

        isAuthorProfileLoading = true
        defer {
            if session == sessionContext, requestID == detailRequestID {
                isAuthorProfileLoading = false
                hasResolvedAuthorProfile = true
            }
        }

        let summary = try? await container.resolve(MyPageRepositoryProtocol.self)
            .fetchMemberProfile(memberId: memberId)
        guard session == sessionContext, requestID == detailRequestID,
              !Task.isCancelled else { return }
        authorProfileSummary = summary
    }

    public static func mergeFetchedNoticeDetail(
        fetched: NoticeDetail,
        fallback: NoticeDetail?
    ) -> NoticeDetail {
        guard let fallback else { return fetched }

        let resolvedGeneration = (!fetched.generation.isEmpty && fetched.generation != "0") ? fetched.generation : fallback.generation
        let resolvedTargetAudience = resolvedTargetAudience(
            primary: fetched.targetAudience,
            fallback: fallback.targetAudience
        )
        let resolvedNickname = resolvedAuthorField(
            primary: fetched.authorNickname,
            fallback: fallback.authorNickname
        )
        let resolvedName = resolvedAuthorField(
            primary: fetched.authorName,
            fallback: fallback.authorName
        ) ?? ""

        return NoticeDetail(
            id: fetched.id,
            generation: resolvedGeneration,
            scope: fetched.scope,
            category: fetched.category,
            isMustRead: fetched.isMustRead,
            shouldNotify: fetched.shouldNotify,
            noticeTab: fetched.noticeTab,
            title: fetched.title,
            content: fetched.content,
            authorID: fetched.authorID,
            authorMemberId: fetched.authorMemberId,
            authorNickname: resolvedNickname,
            authorName: resolvedName,
            authorImageURL: fetched.authorImageURL,
            createdAt: fetched.createdAt,
            updatedAt: fetched.updatedAt,
            targetAudience: resolvedTargetAudience,
            hasPermission: fetched.hasPermission,
            images: fetched.images,
            imageItems: fetched.imageItems,
            links: fetched.links,
            vote: fetched.vote
        )
    }

    private static func resolvedTargetAudience(
        primary: TargetAudience,
        fallback: TargetAudience
    ) -> TargetAudience {
        let resolvedGeneration = (!primary.generation.isEmpty && primary.generation != "0") ? primary.generation : fallback.generation

        return TargetAudience(
            generation: resolvedGeneration,
            scope: primary.scope,
            parts: primary.parts,
            chapterId: primary.chapterId,
            schoolId: primary.schoolId,
            branches: primary.branches,
            schools: primary.schools
        )
    }

    private static func resolvedAuthorField(primary: String?, fallback: String?) -> String? {
        let trimmedPrimary = primary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedPrimary.isEmpty, trimmedPrimary != "알 수 없음" {
            return trimmedPrimary
        }

        let trimmedFallback = fallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedFallback.isEmpty ? nil : trimmedFallback
    }

    /// 공지 리소스 권한 조회
    @MainActor
    public func fetchNoticePermission() async {
        let session = sessionContext
        let requestID = UUID()
        permissionRequestID = requestID
        noticePermission = nil
        if permissionSession != session {
            clearReadStatus()
            reminderDenied = false
            reminderPrompt = nil
        }
        permissionSession = session

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--notice-force-permission") {
            noticePermission = ResourcePermission(
                resourceType: .notice, resourceId: noticeID, grantedPermissions: [.edit, .delete]
            )
            return
        }
        #endif

        do {
            let permission = try await authorizationUseCase.getResourcePermission(
                resourceType: .notice,
                resourceId: noticeID
            )
            guard requestID == permissionRequestID, session == sessionContext,
                  !Task.isCancelled else { return }
            guard permission.resourceType == .notice, permission.resourceId == noticeID else {
                clearReadStatus()
                return
            }
            noticePermission = permission
            readStatusDenied = false
            if !permission.has(.check) { clearReadStatus() }
        } catch {
            guard requestID == permissionRequestID, session == sessionContext,
                  !Task.isCancelled else { return }
            clearReadStatus()
            errorHandler.handle(
                error,
                context: ErrorContext(feature: "Notice", action: "fetchNoticePermission")
            )
        }
    }

    /// 삭제 확인 다이얼로그 표시
    ///
    /// 확인 버튼 탭 시 화면은 즉시 닫고, 삭제 API는 백그라운드로 전송합니다.
    public func showDeleteConfirmation(onDeleteRequested: @escaping () -> Void) {
        alertPrompt = AlertPrompt(
            id: .init(),
            title: "공지 삭제",
            message: "정말 삭제하시겠습니까?",
            positiveBtnTitle: "삭제",
            positiveBtnAction: { [weak self] in
                onDeleteRequested()
                Task {
                    await self?.deleteNotice()
                }
            },
            negativeBtnTitle: "취소",
            isPositiveBtnDestructive: true
        )
    }

    /// 공지 상세 진입 시 1회 읽음 처리
    @MainActor
    public func markAsReadIfNeeded() async -> Bool {
        let session = sessionContext
        guard !hasMarkedAsRead, markingReadSession != session else { return false }
        guard !noticeID.isEmpty && noticeID != "0" else { return false }

        markingReadSession = session
        defer {
            if markingReadSession == session { markingReadSession = nil }
        }
        let memberId = session.memberId
        let readIDs = memberId > 0
            ? try? noticeReadRepository.fetchReadNoticeIDs(memberId: String(memberId))
            : nil

        do {
            try await noticeUseCase.readNotice(noticeId: noticeID)
            guard session == sessionContext, !Task.isCancelled else { return false }
            if memberId > 0 {
                try? noticeReadRepository.markAsRead(
                    noticeId: noticeID, memberId: String(memberId)
                )
            }
            readReceiptSession = session
            if let readIDs, !readIDs.contains(noticeID) {
                trackAnalytics("notice_read_confirmed", [:])
            }
            return true
        } catch {
            guard session == sessionContext, !Task.isCancelled else { return false }
            errorHandler.handle(
                error,
                context: ErrorContext(feature: "Notice", action: "markAsReadIfNeeded")
            )
            return false
        }
    }

    /// 선택한 미확인 대상에게 재알림을 요청합니다.
    @MainActor
    public func sendReminder(targetIds: [String]) async {
        guard !targetIds.isEmpty else { return }
        await submitReminder {
            try await noticeUseCase.sendReminder(noticeId: noticeID, targetIds: targetIds)
        }
    }

    /// 현재 필터와 관계없이 미확인 대상 전체에 재알림을 요청합니다.
    @MainActor
    public func sendReminderToAllUnreadUsers() async {
        await submitReminder(isForAll: true) {
            try await noticeUseCase.sendReminderToAllUnread(noticeId: noticeID)
        }
    }

    @MainActor
    private func submitReminder(
        isForAll: Bool = false,
        request: () async throws -> Void
    ) async {
        guard canSendReminders, !isSendingReminder else { return }
        let session = sessionContext
        isSendingReminder = true
        defer { isSendingReminder = false }

        do {
            try await request()
            guard session == sessionContext, !Task.isCancelled else { return }
            showReminderPrompt(title: "재알림 요청 완료")
        } catch {
            guard session == sessionContext, !Task.isCancelled else { return }
            switch AppError.from(error) {
            case .network(.requestFailed(statusCode: 403, data: _)):
                reminderDenied = true
                showReminderPrompt(title: "재알림을 보낼 권한이 없어요")
            case .repository(.serverError(code: "NOTICE-0014", message: _)) where isForAll,
                 .network(.requestFailed(statusCode: 429, data: _)) where isForAll:
                showReminderPrompt(title: "전체 재알림은 오늘 이미 요청했어요")
            case .repository(.serverError(code: "NOTICE-0015", message: _)) where isForAll:
                showReminderPrompt(title: "재알림을 보낼 미확인 대상이 없어요")
                readStatics = nil
                hasPrefetchedReadStatics = false
                await fetchReadStatus(showLoadingState: false)
            case .network(.requestFailed(statusCode: 404, data: _)) where isForAll:
                showReminderPrompt(title: "이 환경에서는 전체 재알림을 사용할 수 없어요")
            default:
                showReminderPrompt(title: "재알림 요청 실패", message: AppError.from(error).userMessage)
            }
        }
    }

    private func showReminderPrompt(title: String, message: String = "") {
        reminderPrompt = AlertPrompt(
            id: .init(),
            title: title,
            message: message,
            positiveBtnTitle: "확인"
        )
    }

    // MARK: - Update Actions

    /// 공지사항 수정 완료 (제목, 본문)
    @MainActor
    public func updateNoticeContent(title: String, content: String) async {
        noticeState = .loading

        do {
            let updatedNotice = try await noticeUseCase.updateNotice(
                noticeId: noticeID,
                title: title,
                content: content
            )
            let normalizedNotice = normalizeTargetGenerationIfNeeded(in: updatedNotice)
            noticeState = .loaded(normalizedNotice)
            refreshAuthorDisplayName(for: normalizedNotice)

        } catch let error as DomainError {
            noticeState = .failed(.domain(error))
            errorHandler.handle(
                error,
                context: ErrorContext(feature: "Notice", action: "updateNoticeContent")
            )
        } catch let error as RepositoryError {
            noticeState = .failed(.repository(error))
            errorHandler.handle(
                error,
                context: ErrorContext(feature: "Notice", action: "updateNoticeContent")
            )
        } catch let error as NetworkError {
            noticeState = .failed(.network(error))
            errorHandler.handle(
                error,
                context: ErrorContext(feature: "Notice", action: "updateNoticeContent")
            )
        } catch {
            noticeState = .failed(.unknown(message: error.localizedDescription))
            errorHandler.handle(
                error,
                context: ErrorContext(feature: "Notice", action: "updateNoticeContent")
            )
        }
    }

    /// 공지사항 링크 수정
    @MainActor
    public func updateNoticeLinks(links: [String]) async {
        do {
            let updatedNotice = try await noticeUseCase.updateLinks(
                noticeId: noticeID,
                links: links
            )
            let normalizedNotice = normalizeTargetGenerationIfNeeded(in: updatedNotice)
            noticeState = .loaded(normalizedNotice)
            refreshAuthorDisplayName(for: normalizedNotice)
        } catch let error as RepositoryError {
            noticeState = .failed(.repository(error))
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "updateLinks",
                    retryAction: { [weak self] in
                        guard let self = self else { return }
                        Task {
                            await self.updateNoticeLinks(links: links)
                        }
                    }
                )
            )

        } catch {
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "updateLinks",
                    retryAction: { [weak self] in
                        guard let self = self else { return }
                        Task {
                            await self.updateNoticeLinks(links: links)
                        }
                    }
                )
            )
        }
    }

    /// 공지사항 이미지 수정
    @MainActor
    public func updateNoticeImages(imageIds: [String]) async {
        do {
            let updatedNotice = try await noticeUseCase.updateImages(
                noticeId: noticeID,
                imageIds: imageIds
            )
            let normalizedNotice = normalizeTargetGenerationIfNeeded(in: updatedNotice)
            noticeState = .loaded(normalizedNotice)
            refreshAuthorDisplayName(for: normalizedNotice)
        } catch let error as RepositoryError {
            noticeState = .failed(.repository(error))
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "updateImages",
                    retryAction: { [weak self] in
                        guard let self = self else { return }
                        Task {
                            await self.updateNoticeImages(imageIds: imageIds)
                        }
                    }
                )
            )

        } catch {
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "updateImages",
                    retryAction: { [weak self] in
                        guard let self = self else { return }
                        Task {
                            await self.updateNoticeImages(imageIds: imageIds)
                        }
                    }
                )
            )
        }
    }

    /// 투표 응답 처리
    ///
    /// 선택 옵션을 서버로 전송한 뒤 공지 상세를 재조회하여 최신 투표 상태를 반영합니다.
    @MainActor
    public func handleVote(optionIds: [String]) async {
        guard case .loaded = noticeState else {
            return
        }
        guard !isSubmittingVote else { return }

        do {
            isSubmittingVote = true
            defer { isSubmittingVote = false }

            guard !optionIds.isEmpty else {
                throw DomainError.custom(message: "유효한 투표 항목이 없습니다.")
            }

            try await noticeUseCase.submitVoteResponse(
                noticeId: noticeID,
                optionIds: optionIds
            )

            // 서버 반영 결과(득표수/내 선택 상태)를 최신값으로 반영
            let refreshedNotice = try await noticeUseCase.getDetailNotice(noticeId: noticeID)
            let normalizedNotice = normalizeTargetGenerationIfNeeded(in: refreshedNotice)
            noticeState = .loaded(normalizedNotice)
            refreshAuthorDisplayName(for: normalizedNotice)
        } catch let error as DomainError {
            isSubmittingVote = false
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "handleVote",
                    retryAction: { [weak self] in
                        guard let self = self else { return }
                        Task {
                            await self.handleVote(optionIds: optionIds)
                        }
                    }
                )
            )
        } catch let error as RepositoryError {
            isSubmittingVote = false
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "handleVote",
                    retryAction: { [weak self] in
                        guard let self = self else { return }
                        Task {
                            await self.handleVote(optionIds: optionIds)
                        }
                    }
                )
            )
        } catch let error as NetworkError {
            isSubmittingVote = false
            if case .requestFailed(_, let data) = error,
               let data,
               let parsed = try? JSONDecoder().decode(
                     VoteErrorResponse.self, from: data
               ) {
                alertPrompt = AlertPrompt(
                    id: .init(),
                    title: "투표 실패",
                    message: parsed.message ?? error.userMessage,
                    positiveBtnTitle: "확인"
                )
            } else {
                errorHandler.handle(
                    error,
                    context: ErrorContext(
                        feature: "Notice",
                        action: "handleVote",
                        retryAction: { [weak self] in
                            guard let self = self else { return }
                            Task {
                                await self.handleVote(optionIds: optionIds)
                            }
                        }
                    )
                )
            }
        } catch {
            isSubmittingVote = false
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "handleVote",
                    retryAction: { [weak self] in
                        guard let self = self else { return }
                        Task {
                            await self.handleVote(optionIds: optionIds)
                        }
                    }
                )
            )
        }
    }

    /// 투표 응답 수정 처리
    ///
    /// 기존 투표를 수정(PUT)한 뒤 공지 상세를 재조회하여 최신 투표 상태를 반영합니다.
    /// 빈 배열 전송 시 기존 응답이 취소(삭제)됩니다.
    @MainActor
    public func handleUpdateVote(optionIds: [String]) async {
        guard case .loaded = noticeState else { return }
        guard !isSubmittingVote else { return }

        do {
            isSubmittingVote = true
            defer { isSubmittingVote = false }

            try await noticeUseCase.updateVoteResponse(
                noticeId: noticeID,
                optionIds: optionIds
            )

            let refreshedNotice = try await noticeUseCase.getDetailNotice(noticeId: noticeID)
            let normalizedNotice = normalizeTargetGenerationIfNeeded(in: refreshedNotice)
            noticeState = .loaded(normalizedNotice)
            refreshAuthorDisplayName(for: normalizedNotice)
        } catch let error as DomainError {
            isSubmittingVote = false
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "handleUpdateVote",
                    retryAction: { [weak self] in
                        guard let self else { return }
                        Task { await self.handleUpdateVote(optionIds: optionIds) }
                    }
                )
            )
        } catch let error as RepositoryError {
            isSubmittingVote = false
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "handleUpdateVote",
                    retryAction: { [weak self] in
                        guard let self else { return }
                        Task { await self.handleUpdateVote(optionIds: optionIds) }
                    }
                )
            )
        } catch let error as NetworkError {
            isSubmittingVote = false
            if case .requestFailed(_, let data) = error,
               let data,
               let parsed = try? JSONDecoder().decode(
                     VoteErrorResponse.self, from: data
               ) {
                alertPrompt = AlertPrompt(
                    id: .init(),
                    title: "투표 실패",
                    message: parsed.message ?? error.userMessage,
                    positiveBtnTitle: "확인"
                )
            } else {
                errorHandler.handle(
                    error,
                    context: ErrorContext(
                        feature: "Notice",
                        action: "handleUpdateVote",
                        retryAction: { [weak self] in
                            guard let self else { return }
                            Task {
                                await self.handleUpdateVote(optionIds: optionIds)
                            }
                        }
                    )
                )
            }
        } catch {
            isSubmittingVote = false
            errorHandler.handle(
                error,
                context: ErrorContext(
                    feature: "Notice",
                    action: "handleUpdateVote",
                    retryAction: { [weak self] in
                        guard let self else { return }
                        Task {
                            await self.handleUpdateVote(optionIds: optionIds)
                        }
                    }
                )
            )
        }
    }

    // MARK: - Private

    /// 공지 삭제
    @MainActor
    private func deleteNotice() async {
        do {
            try await noticeUseCase.deleteNotice(noticeId: noticeID)
            NotificationCenter.default.post(name: .noticeContentDidChange, object: self)
        } catch let error as RepositoryError {
            handleDeleteError(error)
        } catch let error as DomainError {
            handleDeleteError(error)
        } catch let error as NetworkError {
            handleDeleteError(error)
        } catch {
            handleDeleteError(error)
        }
    }

    /// 삭제 실패 시 ErrorHandler로 에러를 전달하고 재시도 액션을 바인딩합니다.
    private func handleDeleteError(_ error: Error) {
        errorHandler.handle(
            error,
            context: ErrorContext(
                feature: "Notice",
                action: "deleteNotice",
                retryAction: { [weak self] in
                    guard let self = self else { return }
                    Task {
                        await self.deleteNotice()
                    }
                }
            )
        )
    }
    
    private struct VoteErrorResponse: Decodable {
        let message: String?
    }
}
