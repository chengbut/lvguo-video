import SwiftUI

/// 参考视频布局共用件（161）：全部走苹果官方
/// API——.glassEffect 液态玻璃、Material 材质、
/// GlassEffectContainer 成组；不手搓假玻璃。
/// 字体只用现有文本样式，控件作用不在这里改。

/// 元信息胶囊：年份/类型/时长/评分/集数/源名
struct MetaChip: View {
    let text: String
    var systemImage: String? = nil
    var onDark: Bool = false

    var body: some View {
        // 胶囊走实体底不走玻璃：海报/详情一屏多枚
        // 胶囊各采一遍玻璃是嵌套采样热路径；玻璃
        // 只留浮层控件（圆钮/底栏/页头）
        return HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            Text(text)
                .lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(onDark ? Color.white : Color.primary)
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .background(
            onDark
                ? Color.black.opacity(0.38)
                : Color.primary.opacity(0.07),
            in: Capsule())
    }
}

/// 条目元信息胶囊行：源给什么显示什么（内容归
/// 源，宿主不合成）；全空时整行不出现
struct DramaMetaChips: View {
    let item: DramaItem
    var sourceName: String = ""
    var onDark: Bool = false

    private var chips: [(String, String?)] {
        var list: [(String, String?)] = []
        if !sourceName.isEmpty {
            list.append((sourceName, "play.rectangle.on.rectangle"))
        }
        if !item.year.isEmpty {
            list.append((item.year, "calendar"))
        }
        if !item.typeName.isEmpty {
            list.append((item.typeName, "tag"))
        }
        if !item.durationText.isEmpty {
            list.append((item.durationText, "clock"))
        }
        if !item.ratingText.isEmpty {
            list.append((item.ratingText, "star.fill"))
        }
        if item.totalEpisodes > 0 {
            list.append(("共 \(item.totalEpisodes) 集", "list.number"))
        }
        return list
    }

    var body: some View {
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(
                        Array(chips.enumerated()), id: \.offset
                    ) { _, chip in
                        MetaChip(
                            text: chip.0,
                            systemImage: chip.1,
                            onDark: onDark
                        )
                    }
                }
                .padding(.vertical, 2)
            }
            // 1.0.6 横滚胶囊行定宽：不许以内容
            // 理想宽撑宽详情头部/选集父栈
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 玻璃圆钮标签：返回/更多/操作行共用，
/// 视觉圆 40、命中框 44，官方 glassEffect
struct GlassCircleLabel: View {
    let systemImage: String
    var onDark: Bool = false
    var tinted: Bool = false
    /// build271 详情底栏同条 clear 玻璃
    var clearGlass: Bool = false

    var body: some View {
        let glass: Glass = tinted
            ? .regular.tint(.white.opacity(0.35)).interactive()
            : (onDark || clearGlass
                ? .clear.interactive()
                : .regular.interactive())
        return Image(systemName: systemImage)
            .font(.body.weight(.semibold))
            .foregroundStyle(onDark ? Color.white : Color.primary)
            .frame(width: 40, height: 40)
            .glassEffect(glass, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

extension View {
    /// 滚动进出共享动效：官方 scrollTransition，
    /// 离开视口轻微缩放+淡出，进来恢复；只动
    /// 变换不改布局，不碰滚动热路径数据
    func referenceScrollTransition() -> some View {
        modifier(ReferenceScrollTransitionModifier())
    }
}

extension View {
    /// 进详情 zoom 共享动效（官方
    /// navigationTransition .zoom）：有命名空间
    /// 与源 id 才挂，其余入口保持系统 push
    @ViewBuilder
    func zoomDestination(
        namespace: Namespace.ID?, sourceID: String?
    ) -> some View {
        if let namespace, let sourceID, !sourceID.isEmpty {
            navigationTransition(
                .zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
    }
}

/// scrollTransition 只留透明度（去缩放变换，
/// 滚动热路径少一层合成）；reduceMotion 时
/// 完全不挂。网格/选集每格共用此口径
private struct ReferenceScrollTransitionModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.scrollTransition(axis: .vertical) {
                view, phase in
                view.opacity(phase.isIdentity ? 1 : 0.6)
            }
        }
    }
}
