//
//  NoticeAlarmView.swift
//  HomePresentation
//
//  Created by euijjang97 on 7/30/26.
//

import CoreDesignSystem
import CoreDomain
import CoreUIComponents
import HomeDomain
import SwiftUI
import UMCFoundation

public struct NoticeAlarmView: View {

    @AppStorage(AppStorageKey.memberId) private var memberId = ""
    @State private var viewModel: NotificationArchiveViewModel

    private let currentScope: () -> NotificationArchiveViewModel.Scope?
    private let supportsDeepLink: (URL) -> Bool
    private let openDeepLink: (URL) -> Void

    public init(
        useCase: FetchNotificationArchiveUseCase,
        session: UserSessionManager,
        serverURL: @escaping () -> URL,
        supportsDeepLink: @escaping (URL) -> Bool,
        openDeepLink: @escaping (URL) -> Void
    ) {
        let currentScope: () -> NotificationArchiveViewModel.Scope? = {
            guard let memberId = AppStorageKey.memberIdString(), !memberId.isEmpty else {
                return nil
            }
            return NotificationArchiveViewModel.Scope(
                memberId: memberId, sessionRevision: session.sessionRevision, serverURL: serverURL()
            )
        }
        self.currentScope = currentScope
        self.supportsDeepLink = supportsDeepLink
        self.openDeepLink = openDeepLink
        _viewModel = State(initialValue: NotificationArchiveViewModel(
            useCase: useCase, currentScope: currentScope
        ))
    }

    public var body: some View {
        let scope = memberId.isEmpty ? nil : currentScope()
        List {
            if scope == nil {
                statusRow("로그인이 필요해요", image: "person.crop.circle")
            } else if viewModel.scope != scope {
                loadingRow
            } else {
                archiveRows
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .umcDefaultBackground()
        .navigation(naviTitle: NavigationTitle.Notice.alarmArchive, displayMode: .inline)
        .task(id: scope) { await viewModel.refresh() }
        .refreshable { await viewModel.refresh() }
    }

    @ViewBuilder
    private var archiveRows: some View {
        if let failure = viewModel.failure {
            failureRow(failure)
        } else if !viewModel.hasLoaded || (viewModel.isLoading && viewModel.notifications.isEmpty) {
            loadingRow
        } else if viewModel.notifications.isEmpty {
            statusRow(
                "알림 내역이 없습니다.",
                image: "bell.slash",
                description: "새로운 소식이 도착하면 이곳에 표시됩니다."
            )
        }

        ForEach(viewModel.notifications) { notice in
            Group {
                if let url = notice.deepLink, supportsDeepLink(url) {
                    Button {
                        openDeepLink(url)
                    } label: {
                        NoticeAlarmCard(notice: notice)
                    }
                    .buttonStyle(.plain)
                } else {
                    NoticeAlarmCard(notice: notice)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(DefaultConstant.defaultListPadding)
        }

        if viewModel.hasNextPage && viewModel.failure == nil {
            Button("알림 더 보기") {
                Task { await viewModel.loadMore() }
            }
            .disabled(viewModel.isLoading)
        }
    }

    private var loadingRow: some View {
        ProgressView("알림을 불러오는 중")
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
    }

    @ViewBuilder
    private func failureRow(_ failure: NotificationArchiveViewModel.Failure) -> some View {
        switch failure {
        case .unsupported:
            statusRow("이 서버는 알림 보관함을 지원하지 않아요", image: "bell.slash")
        case .unauthorized:
            statusRow("알림을 볼 수 없어요", image: "lock",
                      description: "로그인 상태와 접근 권한을 확인해 주세요.")
        case .retryable:
            RetryContentUnavailableView(
                title: "알림을 불러오지 못했어요",
                systemImage: "exclamationmark.triangle",
                description: "잠시 후 다시 시도해 주세요.",
                isRetrying: viewModel.isLoading
            ) {
                await viewModel.retry()
            }
            .listRowSeparator(.hidden)
        }
    }

    private func statusRow(_ title: String, image: String, description: String? = nil) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: image)
        } description: {
            if let description { Text(description) }
        }
        .listRowSeparator(.hidden)
    }
}
