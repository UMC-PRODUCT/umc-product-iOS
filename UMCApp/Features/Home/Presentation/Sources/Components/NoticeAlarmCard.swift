//
//  NoticeAlarmCard.swift
//  HomePresentation
//
//  Created by euijjang97 on 1/20/26.
//

import CoreDesignSystem
import HomeDomain
import SwiftUI
import UMCFoundation

/// 알림 제목·본문·서버 생성 시각과 첨부 이미지를 표시한다.
struct NoticeAlarmCard: View {

    // MARK: - Property

    let notice: ArchivedNotification

    // MARK: - Constants

    fileprivate enum Constants {
        static let iconSize: CGFloat = 24
        static let iconPadding: CGFloat = 8
        static let iconBackgroundOpacity: CGFloat = 0.2
        static let contentLineLimit: Int = 2
    }

    // MARK: - Body

    var body: some View {
        HStack(alignment: .top, spacing: DefaultSpacing.spacing16) {
            icon
            VStack(alignment: .leading, spacing: DefaultSpacing.spacing8) {
                info
                if let imageURL = notice.imageURL, imageURL.scheme?.lowercased() == "https",
                   imageURL.host() != nil {
                    AsyncImage(url: imageURL) { image in
                        image.resizable()
                            .scaledToFit()
                            .frame(maxHeight: 96)
                            .accessibilityHidden(true)
                    } placeholder: {
                        EmptyView()
                    }
                }
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: - Component

    private var icon: some View {
        Image(systemName: NoticeAlarmType.info.image)
            .renderingMode(.template)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: Constants.iconSize, height: Constants.iconSize)
            .fontWeight(.semibold)
            .foregroundStyle(NoticeAlarmType.info.color)
            .padding(Constants.iconPadding)
            .background(NoticeAlarmType.info.color.opacity(Constants.iconBackgroundOpacity), in: .circle)

    }

    private var info: some View {
        VStack(alignment: .leading, spacing: DefaultSpacing.spacing8) {
            titleRow

            Text(notice.body)
                .appFont(.subheadline, color: .grey600)
                .multilineTextAlignment(.leading)
                .lineLimit(Constants.contentLineLimit)
        }
    }

    private var titleRow: some View {
        HStack {
            Text(notice.title)
                .appFont(.callout, weight: .semibold, color: .grey900)

            Spacer()

            Text(notice.createdAt.timeAgoText)
                .appFont(.footnote, color: .grey500)
        }
    }
}
