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
        let glass: Glass = onDark ? .clear : .regular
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
        .glassEffect(glass, in: Capsule())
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
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                            MetaChip(
                                text: chip.0,
                                systemImage: chip.1,
                                onDark: onDark
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }
}

/// 整页封面模糊染色背景：封面图放大模糊 +
/// 系统 Material 压暗，详情页整页共用
struct BlurredCoverBackground: View {
    let coverURL: String
    let source: String

    var body: some View {
        ZStack {
            Color(.systemBackground)
            if !coverURL.isEmpty {
                CoverImageView(
                    url: CoverURL.make(coverURL),
                    maxPixelSize: 720
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .blur(radius: 60)
                .coverBlur(source: source, explore: false)
            }
            Rectangle()
                .fill(.ultraThinMaterial)
            LinearGradient(
                colors: [
                    Color.black.opacity(0.18),
                    Color(.systemBackground).opacity(0.72),
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}

/// 玻璃圆钮标签：返回/更多/操作行共用，
/// 视觉圆 40、命中框 44，官方 glassEffect
struct GlassCircleLabel: View {
    let systemImage: String
    var onDark: Bool = false
    var tinted: Bool = false

    var body: some View {
        let glass: Glass = tinted
            ? .regular.tint(.white.opacity(0.35)).interactive()
            : (onDark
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
        scrollTransition(axis: .vertical) { content, phase in
            content
                .opacity(phase.isIdentity ? 1 : 0.55)
                .scaleEffect(phase.isIdentity ? 1 : 0.96)
        }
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
