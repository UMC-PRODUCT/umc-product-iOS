//
//  MyPageFeatureView.swift
//  MyPagePresentation
//
//  Created by euijjang97 on 3/6/26.
//

import CoreDI
import CoreRouting
import CoreUIComponents
import SwiftUI

/// 마이페이지가 요청하는 명함 진입 지점.
///
/// MyPage는 ``BusinessCardDestination``(BusinessCardPresentation 소유 목적지 enum)을 직접
/// 참조하지 않는다 — 목적지 타입까지 그 모듈에 결합시키면 App 셸의 중개 없이 Feature가
/// 서로의 네비게이션을 직접 다루게 된다. 그래서 이 중립 enum을 MyPage가 소유하고,
/// App 셸이 이를 `BusinessCardDestination`으로 번역해 탭 스택에 쌓는다.
/// (명함 카드 UI 자체는 `BusinessCardFaceView`를 재사용하므로 BusinessCardPresentation을
/// import하지만, 그건 화면 조립이지 네비게이션 결합이 아니다.)
///
/// 내 정보 편집은 여기 없다 — 프로필 스냅샷이 필요해 App 셸 번역이 부적합하므로, MyPage 내부에서
/// `MyPageDestination.cardEdit(profileData:)`로 직접 push한다.
public enum BusinessCardEntry: Hashable, Sendable {
    /// 명함첩 — 받은 명함 그리드.
    case receivedCards
    /// 내 명함 QR.
    case cardQR
    /// 근거리 명함 교환 세션.
    case exchange
}

/// MyPage 탭의 공개 진입점.
///
/// 탭 셸이 이 타입만 알면 되도록 DI 컨테이너·에러 핸들러 확보를 여기서 끝내고,
/// 실제 화면 조립은 모듈 내부의 ``MyPageView``가 맡는다.
public struct MyPageFeatureView<DetailRoot: View>: View {

    // MARK: - Property

    @Environment(\.di) private var di

    private let onOpenBusinessCard: (BusinessCardEntry) -> Void
    private let onOpenStudy: () -> Void
    private let onOpenProjects: () -> Void
    private let detailRoot: (AnyView, AnyHashable?) -> DetailRoot

    // MARK: - Init

    /// - Parameters:
    ///   - onOpenBusinessCard: 명함 카드·「받은 명함」 행 탭 시 App 셸에 명함 진입을 요청한다.
    ///     App 셸이 ``BusinessCardEntry``를 `BusinessCardDestination`으로 번역해 push한다.
    ///   - onOpenStudy: 「나의 스터디」 행 탭 시 App 셸에 스터디 화면 진입을 요청한다. 스터디의
    ///     Activity 피처의 커리큘럼을 MyPage 스택에 표시하는 조립은 App 셸이 맡는다.
    ///   - onOpenProjects: 「내 프로젝트」 행 탭 시 App 셸에 Project 화면 진입을 요청한다 (#1476).
    public init(
        onOpenBusinessCard: @escaping (BusinessCardEntry) -> Void,
        onOpenStudy: @escaping () -> Void,
        onOpenProjects: @escaping () -> Void,
        @ViewBuilder detailRoot: @escaping (AnyView, AnyHashable?) -> DetailRoot
    ) {
        self.onOpenBusinessCard = onOpenBusinessCard
        self.onOpenStudy = onOpenStudy
        self.onOpenProjects = onOpenProjects
        self.detailRoot = detailRoot
    }

    // MARK: - Body

    public var body: some View {
        MyPageSplitContent(
            container: di,
            onOpenBusinessCard: onOpenBusinessCard,
            onOpenStudy: onOpenStudy,
            onOpenProjects: onOpenProjects,
            detailRoot: detailRoot
        )
    }
}

private struct MyPageSplitContent<DetailRoot: View>: View {
    @State private var viewModel: MyPageViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(PathStore.self) private var pathStore
    let container: DIContainer
    let onOpenBusinessCard: (BusinessCardEntry) -> Void
    let onOpenStudy: () -> Void
    let onOpenProjects: () -> Void
    let detailRoot: (AnyView, AnyHashable?) -> DetailRoot

    private enum Overview: Hashable { case profile }

    init(
        container: DIContainer,
        onOpenBusinessCard: @escaping (BusinessCardEntry) -> Void,
        onOpenStudy: @escaping () -> Void,
        onOpenProjects: @escaping () -> Void,
        @ViewBuilder detailRoot: @escaping (AnyView, AnyHashable?) -> DetailRoot
    ) {
        self.container = container
        self.onOpenBusinessCard = onOpenBusinessCard
        self.onOpenStudy = onOpenStudy
        self.onOpenProjects = onOpenProjects
        self.detailRoot = detailRoot
        _viewModel = State(initialValue: MyPageViewModel(container: container))
    }

    var body: some View {
        TabSplitView(.mypage) {
            page(showsOverview: false).disabled(!canSelect)
        } detail: { root in
            detailRoot(AnyView(localDetail(root)), root)
                .navigationDestination(for: MyPageDestination.self) { destination in
                    MyPageRoutingView(destination: destination, container: container)
                        .environment(\.closeDetailRoot, CloseDetailRootAction())
                }
        }
    }

    @ViewBuilder
    private func localDetail(_ root: AnyHashable?) -> some View {
        if let destination = root?.base as? MyPageDestination {
            MyPageRoutingView(destination: destination, container: container)
                .id(destination)
        } else {
            page(showsOverview: true)
        }
    }

    private var canSelect: Bool {
        let root = pathStore.detailRoot(of: .mypage)
        return MyPageSplitSelection.canReplace(
            path: pathStore[.mypage],
            root: root?.base is Overview ? nil : root
        )
    }

    private func page(showsOverview: Bool) -> some View {
        MyPageView(
            container: container,
            onOpenBusinessCard: { entry in openExternal { onOpenBusinessCard(entry) } },
            onOpenStudy: { openExternal(onOpenStudy) },
            onOpenProjects: { openExternal(onOpenProjects) },
            viewModel: viewModel,
            showsOverview: showsOverview,
            showsSidebarCard: horizontalSizeClass != .regular,
            onShowOverview: showOverview,
            onSelectDestination: select
        )
    }

    private func showOverview() {
        guard canSelect else { return }
        pathStore.replaceDetailRoot(Overview.profile, on: .mypage)
    }

    private func select(_ destination: MyPageDestination) {
        guard canSelect else { return }
        pathStore.replaceDetailRoot(destination, on: .mypage)
    }

    private func openExternal(_ action: () -> Void) {
        guard canSelect else { return }
        pathStore.popToRoot(.mypage)
        action()
    }
}

/// 편집·인증 및 알 수 없는 경로는 사이드바 선택으로 교체하지 않는다.
enum MyPageSplitSelection {
    static func canReplace(path: NavigationPath, root: AnyHashable?) -> Bool {
        guard path.isEmpty else { return false }
        guard let root else { return true }
        guard let destination = root.base as? MyPageDestination else { return false }
        return isReadOnly(destination)
    }

    static func isReadOnly(_ destination: MyPageDestination) -> Bool {
        switch destination {
        case .activityLogs, .certificates: true
        case .cardEdit, .settings, .changeEmail, .changePassword, .registerPassword: false
        }
    }
}
