//
//  CommunityFeatureView.swift
//  CommunityPresentation
//
//  Created by euijjang97 on 3/6/26.
//

import SwiftUI

import CommunityDomain
import CoreDesignSystem
import CoreDI
import CoreRouting
import CoreUIComponents
import NoticeDomain
import UMCFoundation

/// 커뮤니티 탭 진입점.
///
/// 목록과 상세의 네이티브 분할 화면을 소유하며, 상세 경로는 App의 `PathStore`를 공유한다.
/// App 소유 목적지는 `detailRoot` 빌더가 스택 루트에 등록해 Feature 역방향 의존을 만들지 않는다.
public struct CommunityFeatureView<DetailRoot: View>: View {

    // MARK: - Property

    /// 공지 링크 카드 탭. 공지 상세 목적지는 App 소유(`NavigationDestination`)라 Feature 가
    /// 직접 push 할 수 없다 — 홈 탭이 쓰는 콜백 방식을 그대로 따른다 (#1027).
    private let onNoticeSelected: (NoticeDetail) -> Void
    private let detailRoot: (AnyView, AnyHashable?) -> DetailRoot

    @Environment(PathStore.self) private var pathStore
    @Environment(\.di) private var di
    @Environment(ErrorHandler.self) private var errorHandler

    // MARK: - Init

    public init(
        onNoticeSelected: @escaping (NoticeDetail) -> Void,
        @ViewBuilder detailRoot: @escaping (AnyView, AnyHashable?) -> DetailRoot
    ) {
        self.onNoticeSelected = onNoticeSelected
        self.detailRoot = detailRoot
    }

    // MARK: - Body

    public var body: some View {
        CommunitySplitContent(
            viewModel: CommunityThreadListViewModel(
                listUseCase: di.resolve(CommunityThreadListUseCaseProtocol.self),
                roomUseCase: di.resolve(CommunityThreadRoomUseCaseProtocol.self),
                errorHandler: errorHandler,
                blockState: di.resolve(CommunityMemberBlockState.self)
            ),
            detailRoot: detailRoot
        )
        // 메시지 본문의 텍스트 링크와 링크 카드가 모두 `openURL` 로 들어온다. 여기 한 번만
        // 가로채면 두 경로가 같은 규칙을 타고, 외부 URL 은 손대지 않은 채 사파리로 나간다.
        .environment(\.openURL, OpenURLAction(handler: handle))
    }

    // MARK: - Function

    private func handle(_ url: URL) -> OpenURLAction.Result {
        guard let link = MessageLink.parse(url) else { return .systemAction }
        open(link)
        return .handled
    }

    /// - Note: 스레드는 제목을 모른 채 push 한다. 채팅방이 헤더를 받으면 principal 툴바가
    ///   `navigationTitle` 을 덮으므로, 비어 있는 건 로딩 동안뿐이다.
    /// - Note: 비멤버 차단은 여기서 하지 않는다. 리스트 탭·딥링크·링크 카드가 모두 같은
    ///   채팅방으로 모이므로 게이트는 그 안(`CommunityThreadRoomViewModel.load()`)에 둔다.
    private func open(_ link: MessageLink) {
        switch link {
        case .thread(let id):
            pathStore.push(
                CommunityDestination.threadRoom(threadId: id, title: ""),
                on: .community
            )

        case .notice:
            Task { await openNotice(link) }
        }
    }

    /// 공지 상세 목적지가 모델을 통째로 받으므로, 카드가 이미 받아 둔 메타를 다시 꺼내 쓴다.
    /// UseCase 가 링크별로 캐시하고 있어 카드가 떠 있는 상태에서의 탭은 네트워크를 타지 않는다.
    private func openNotice(_ link: MessageLink) async {
        do {
            let preview = try await di
                .resolve(MessageLinkPreviewUseCaseProtocol.self)
                .preview(for: link)
            guard let notice = preview.notice else { return }
            onNoticeSelected(notice)
        } catch {
            errorHandler.handle(error, context: ErrorContext(
                feature: "Community",
                action: "openNoticeLink"
            ))
        }
    }
}

/// 크기 변화와 무관하게 목록·상세 스택을 같은 위치에 유지한다.
private struct CommunitySplitContent<DetailRoot: View>: View {
    @State private var viewModel: CommunityThreadListViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var hasComposerChanges = false
    @State private var pendingThread: CommunityThread?
    @Environment(PathStore.self) private var pathStore
    @Environment(\.di) private var di
    @Environment(ErrorHandler.self) private var errorHandler
    let detailRoot: (AnyView, AnyHashable?) -> DetailRoot

    init(
        viewModel: CommunityThreadListViewModel,
        @ViewBuilder detailRoot: @escaping (AnyView, AnyHashable?) -> DetailRoot
    ) {
        _viewModel = State(initialValue: viewModel)
        self.detailRoot = detailRoot
    }

    var body: some View {
        TabSplitView(.community) {
            threadList.disabled(!canSelectThread)
        } detail: { root in
            detailRoot(AnyView(detailContent(root)), root)
                .navigationDestination(for: CommunityDestination.self) { destination in
                    roomDestination(destination)
                        .environment(\.closeDetailRoot, CloseDetailRootAction())
                }
        }
        .onChange(of: pathStore.detailRoot(of: .community)) { _, _ in
            hasComposerChanges = false
        }
        .confirmationDialog(
            "작성 중인 메시지를 지우고 다른 스레드로 이동할까요?",
            isPresented: Binding(
                get: { pendingThread != nil },
                set: { if !$0 { pendingThread = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let thread = pendingThread {
                Button("지우고 이동", role: .destructive) { openThread(thread) }
            }
            Button("계속 작성", role: .cancel) { pendingThread = nil }
        }
    }

    private var threadList: some View {
        CommunityThreadListView(
            viewModel: viewModel,
            selectedThreadID: selectedThreadID,
            onThreadSelected: selectThread
        )
    }

    /// 분할 화면에서 아직 스레드를 고르지 않은 상세 열.
    private var emptyDetail: some View {
        ContentUnavailableView(
            "스레드를 선택해 주세요",
            systemImage: "bubble.left.and.bubble.right",
            description: Text("목록에서 스레드를 선택하면 대화를 확인할 수 있어요.")
        )
        .navigationTitle("커뮤니티")
        .background(
            (horizontalSizeClass == .regular ? Color.Surface.content : Color.Surface.canvas)
                .ignoresSafeArea()
        )
    }

    @ViewBuilder
    private func detailContent(_ root: AnyHashable?) -> some View {
        if let destination = root?.base as? CommunityDestination {
            roomDestination(destination).id(destination)
        } else {
            emptyDetail
        }
    }

    private func roomDestination(_ destination: CommunityDestination) -> some View {
        CommunityRoutingView(
            destination: destination,
            container: di,
            errorHandler: errorHandler,
            onThreadCreated: { viewModel.insertCreated($0) },
            onThreadUpdated: { viewModel.applyUpdated($0) },
            onThreadRemoved: { viewModel.removeThread(threadId: $0) },
            onThreadKicked: { threadId in
                Task { await viewModel.acknowledgeKick(threadId: threadId) }
            },
            onThreadToggled: { viewModel.applyToggles($0) },
            onComposerChange: { hasComposerChanges = $0 }
        )
    }

    private var selectedThreadID: String? {
        guard let destination = pathStore.detailRoot(of: .community)?.base
            as? CommunityDestination,
              case .threadRoom(let threadID, _) = destination else { return nil }
        return threadID
    }

    private var canSelectThread: Bool {
        CommunitySplitSelection.canReplaceRoom(
            path: pathStore[.community], root: pathStore.detailRoot(of: .community)
        )
    }

    private func selectThread(_ thread: CommunityThread) {
        guard canSelectThread else { return }
        if selectedThreadID == thread.id {
            viewModel.markThreadRead(threadId: thread.id)
            viewModel.recordCurrentSearch()
        } else if hasComposerChanges {
            pendingThread = thread
        } else {
            openThread(thread)
        }
    }

    private func openThread(_ thread: CommunityThread) {
        guard canSelectThread else { return }
        viewModel.markThreadRead(threadId: thread.id)
        viewModel.recordCurrentSearch()
        hasComposerChanges = false
        pathStore.replaceDetailRoot(
            CommunityDestination.threadRoom(threadId: thread.id, title: thread.title),
            on: .community
        )
        pendingThread = nil
    }
}

/// 생성·편집·참여자 목록 위에서는 사이드바 선택을 잠근다.
enum CommunitySplitSelection {
    static func canReplaceRoom(path: NavigationPath, root: AnyHashable?) -> Bool {
        guard path.isEmpty else { return false }
        guard let root else { return true }
        guard let destination = root.base as? CommunityDestination,
              case .threadRoom = destination else { return false }
        return true
    }
}
