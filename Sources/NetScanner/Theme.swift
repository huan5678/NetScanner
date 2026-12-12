import SwiftUI

/// 巨字指令台的共用樣式（見 DESIGN.md）：電光橙只用在「指令」與「需要注意」
enum Theme {
    static let accent = Color(red: 1, green: 0.416, blue: 0.102)
    static let onAccent = Color(white: 0.08)
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

/// 主要動作按鈕：橙底深色字（白字在橙底對比不足）
struct AccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 12)
            .frame(minHeight: 26)
            .background(Theme.accent.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
            // 按下時微縮，讓人知道按到了；「減少動態效果」時不縮放
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 頁面標題列：橙底指令標記 + 大號等寬標題 + 粗底線，跟「所有主機」的指令列同一個語言
struct PageHeading<Trailing: View>: View {
    let command: String
    let title: String
    var detail: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: command)
                    .font(Theme.mono(12, .bold))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Theme.accent)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(Theme.mono(26, .bold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                trailing()
            }
            Rectangle().fill(.primary).frame(height: 2)
            if let detail {
                Text(verbatim: detail).font(Theme.mono(12)).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

extension PageHeading where Trailing == EmptyView {
    init(command: String, title: String, detail: String? = nil) {
        self.init(command: command, title: title, detail: detail) { EmptyView() }
    }
}

/// 頁面裡的一個區塊：小標題、淡底內容、說明。取代系統分組表單，寬度跟頁面標題對齊
struct Panel<Content: View, Trailing: View>: View {
    let title: LocalizedStringKey
    var footer: LocalizedStringKey?
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                trailing()
            }
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            if let footer {
                Text(footer).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension Panel where Trailing == EmptyView {
    init(title: LocalizedStringKey, footer: LocalizedStringKey? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, footer: footer, trailing: { EmptyView() }, content: content)
    }
}
