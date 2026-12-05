import SwiftUI

struct CommonIssuesTipView: View {
    var onDismiss: () -> Void
    
    var body: some View {
        Section {
            HStack(spacing: 15) {
                Image(systemName: "exclamationmark.bubble")
                    .font(.title)
                    .foregroundColor(.gray)
                
                VStack(alignment: .leading, spacing: 3) {
                    VStack(alignment: .leading) {
                        Text("common_issues_tip_title".localized)
                            .font(.headline)
                    }
                    
                    Link(
                        // 与"检查更新"同一条规矩：这份文档是**这个构建**的文档，
                        // 地址跟着构建仓库走。fork 出来的构建把人送到自己的副本，
                        // 而不是上游那份 —— 否则上游会收到一堆不是自己发出去的版本的问题。
                        destination: URL(
                            string: "https://github.com/\(EeveeSpotify.repoSlug)/blob/main/common_issues.md"
                        )!,
                        label: {
                            VStack {
                                Text("\("common_issues_tip_message".localized) ")
                                    .foregroundColor(.white)
                                
                                + Text("common_issues_tip_button".localized)
                                    .foregroundColor(EeveeSettingsView.spotifyAccentColor)
                                
                                + Text(".")
                                    .foregroundColor(.white)
                            }
                            .font(.subheadline)
                        }
                    )
                }
                
                Spacer()
                
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .foregroundColor(Color(UIColor.systemGray2))
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.vertical, 5)
        }
    }
}
