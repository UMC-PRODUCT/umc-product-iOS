//
//  ReceivedCardDetailViewModel.swift
//  BusinessCardPresentation
//
//  Created by One on 8/28/26.
//

import CoreGraphics
import Foundation
import BusinessCardDomain
import UMCFoundation

// MARK: - Constants

private enum Constants {
    static let feature = "BusinessCard"

    static let deleteTitle = "명함을 삭제할까요?"
    static let deleteConfirm = "삭제"
    static let deleteCancel = "취소"

    /// 앱 전반이 해요체라 「지웁니다」만 합쇼체로 어긋나 있었다 (#1236 확정).
    static func deleteMessage(name: String) -> String {
        "\(name) 님의 명함을 명함첩에서 지워요. 다시 교환하기 전까지 되돌릴 수 없어요."
    }
}

/// 받은 명함 상세 (#1227).
///
/// 명함첩의 저장본으로 시작하고, 공개 프로필에서 사진과 링크를 다시 읽는다.
///
/// - Important: `@MainActor` — 명함첩 저장소가 SwiftData `mainContext` 를 탄다.
@MainActor
@Observable
public final class ReceivedCardDetailViewModel {

    // MARK: - Property

    public private(set) var card: ReceivedCard

    /// 명함 뒷면(그 사람의 연락처·링크) 표시 여부.
    public var isFlipped = false

    /// 교환 맥락 메모 입력 바인딩.
    public var contextDraft: String

    public var alertPrompt: AlertPrompt?

    /// 상대 명함 링크 QR. 생성 실패는 화면을 막지 않는다 — 뒷면 QR 자리가 빌 뿐이다.
    /// 삭제가 끝났다. 화면이 이 값을 보고 스스로 닫는다.
    public private(set) var isDeleted = false

    private let deleteReceivedCard: DeleteReceivedCardUseCaseProtocol
    private let updateExchangeContext: UpdateExchangeContextUseCaseProtocol
    private let errorHandler: ErrorHandler
    private let fetchPeerCard: FetchPeerCardUseCaseProtocol?

    // MARK: - Init

    public init(
        card: ReceivedCard,
        deleteReceivedCard: DeleteReceivedCardUseCaseProtocol,
        updateExchangeContext: UpdateExchangeContextUseCaseProtocol,
        errorHandler: ErrorHandler,
        fetchPeerCard: FetchPeerCardUseCaseProtocol? = nil
    ) {
        self.card = card
        self.contextDraft = card.exchangeContext ?? ""
        self.deleteReceivedCard = deleteReceivedCard
        self.updateExchangeContext = updateExchangeContext
        self.errorHandler = errorHandler
        self.fetchPeerCard = fetchPeerCard
    }

    // MARK: - Function

    public func refreshPublicProfile() async {
        let memberId = card.profile.memberId
        guard let fetchPeerCard, !memberId.isEmpty, !isDeleted else { return }

        guard let latest = try? await fetchPeerCard.fetchPublicFields(memberId: memberId),
              !Task.isCancelled, !isDeleted else { return }
        let profile = card.profile
        card = ReceivedCard(
            id: card.id,
            profile: MyCard(
                memberId: profile.memberId,
                name: profile.name,
                nickname: profile.nickname,
                part: profile.part,
                generation: profile.generation,
                university: profile.university,
                email: profile.email,
                github: latest.links[.github],
                linkedIn: latest.links[.linkedIn],
                blog: latest.links[.blog],
                instagram: latest.links[.instagram],
                personal: latest.links[.personal],
                avatarURL: latest.avatarURL,
                partRaw: profile.partRaw,
                linkPriority: profile.linkPriority
            ),
            exchangedAt: card.exchangedAt,
            exchangeContext: card.exchangeContext,
            exchangeMethod: card.exchangeMethod
        )
    }

    /// 편집 화면을 따로 두지 않는다 — 메모 한 줄이라 포커스가 빠질 때 저장한다.
    /// 값이 그대로면 저장소를 건드리지 않는다.
    public func commitContext() async {
        let trimmed = contextDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (card.exchangeContext ?? "") else { return }

        do {
            let updated = try await updateExchangeContext.execute(card: card, context: trimmed)
            card = card.updatingExchangeContext(updated.exchangeContext)
            contextDraft = card.exchangeContext ?? ""
        } catch {
            errorHandler.handle(
                error,
                context: ErrorContext(feature: Constants.feature, action: "updateExchangeContext")
            )
        }
    }

    /// 명함첩은 서버 사본이 없다 — 지우면 다시 교환하기 전까지 복구할 수 없어서
    /// 확인을 한 번 받는다 (그리드 컨텍스트 메뉴와 같은 규칙).
    public func requestDelete() {
        alertPrompt = AlertPrompt(
            title: Constants.deleteTitle,
            message: Constants.deleteMessage(name: card.profile.name),
            positiveBtnTitle: Constants.deleteConfirm,
            positiveBtnAction: { [weak self] in
                Task { await self?.delete() }
            },
            negativeBtnTitle: Constants.deleteCancel,
            isPositiveBtnDestructive: true
        )
    }

    // MARK: - Private Function

    private func delete() async {
        do {
            try await deleteReceivedCard.execute(id: card.id)
            isDeleted = true
        } catch {
            errorHandler.handle(
                error,
                context: ErrorContext(feature: Constants.feature, action: "deleteReceivedCard")
            )
        }
    }
}
