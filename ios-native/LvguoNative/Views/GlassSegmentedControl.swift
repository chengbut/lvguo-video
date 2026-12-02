import SwiftUI

/// 站源 / 文件源切换（与 Flutter 版信息架构一致：首页与历史页顶部同款分段开关）
enum SourceKind: String, CaseIterable, Identifiable {
    case station = "站源"
    case file = "文件源"

    var id: String { rawValue }
    var title: String { rawValue }
}

/// iOS 26 原生液态玻璃分段控件：
/// 外壳与选中胶囊都是真 glassEffect 材质，选中胶囊用 glassEffectID 在容器内形变移动，不是贴图。
/// 选中态去绿（修复轮 21，条目 3）：旧版主题绿 tint 被用户问
/// 「背景为啥是绿色的」，改中性半透明白 tint，全 App 同类
/// 选中胶囊统一此口径。compact 为首页悬浮页头单行布局而
/// 设（修复轮 21，条目 2）：分段与切换钮、搜索钮同排，
/// 横向内边距收紧才放得下；流内用法保持默认尺寸
struct GlassSegmentedControl: View {
    @Binding var selection: SourceKind
    var compact: Bool = false
    @Namespace private var glassNamespace

    var body: some View {
        GlassEffectContainer(spacing: compact ? 4 : 6) {
            HStack(spacing: compact ? 4 : 6) {
                ForEach(SourceKind.allCases) { kind in
                    ZStack {
                        if selection == kind {
                            Color.clear
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .glassEffect(
                                    .regular.tint(.white.opacity(0.35)).interactive(),
                                    in: Capsule()
                                )
                                .glassEffectID("selection", in: glassNamespace)
                        }
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                selection = kind
                            }
                        } label: {
                            Text(kind.title)
                                .font(.subheadline.weight(selection == kind ? .semibold : .regular))
                                .padding(.horizontal, compact ? 11 : 18)
                                .padding(.vertical, compact ? 6 : 8)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .fixedSize()
                }
            }
            .padding(compact ? 4 : 5)
            .glassEffect(.regular, in: Capsule())
        }
    }
}
