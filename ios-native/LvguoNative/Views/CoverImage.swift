import SwiftUI
import UIKit

/// 封面模糊修饰器，对齐 Flutter CoverBlurScope.blurs：
/// 模糊按钮开启 && (本页是探索面 || 模糊所有界面) &&
/// (模式 = 全部 || (模式 = 仅限制级 && 该模块声明 adult))。
/// 首页眼睛按钮切换的是 CoverBlurState.mode（会话状态）。
struct CoverBlurModifier: ViewModifier {
    let source: String
    let explore: Bool

    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var blurState: CoverBlurState
    @EnvironmentObject private var moduleStore: ModuleStore

    func body(content: Content) -> some View {
        let adult = moduleStore.modules
            .first { $0.id == source }?.manifest?.adult == true
        let blurred = blurState.blurs(
            sourceIsAdult: adult, explore: explore, appearance: appearance
        )
        return content.blur(radius: blurred ? 16 : 0)
    }
}

extension View {
    /// 给封面图挂模糊判定：source 是封面所属模块 id，
    /// explore 表示首页/搜索这类探索面（不受「模糊所有界面」开关限制）
    func coverBlur(source: String, explore: Bool) -> some View {
        modifier(CoverBlurModifier(source: source, explore: explore))
    }
}

/// 网格封面框（修复轮 31）：2:3 定死、图层强制裁切
/// 在框内——横版封面再宽也只能待在自己格子里。
/// 教训（2.1.0 真机）：旧写法 RoundedRectangle +
/// overlay(CoverImageView)，图片视图（ZStack + 满幅
/// 图）会按图片自身比例把布局撑出格外，图串到邻格、
/// 点到的是邻格溢出的图（点第一格进第二格）；只读
/// 代码验不出来。本框改用 Color.clear 定框（颜色层
/// 不会被内容撑大），图层 frame 定界 + clipped 双
/// 重收口，点击形与可见框严格一致。四处网格共用
struct CoverFrame: View {
    let coverURL: String
    var cornerRadius: CGFloat = 14

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(.quaternary)
                    if coverURL.isEmpty {
                        Image(systemName: "play.rectangle.on.rectangle")
                            .foregroundStyle(.secondary)
                    } else {
                        CoverImageView(url: URL(string: coverURL))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

/// 可变宽高比封面框（2.3.1 瀑布流）：封面按真实比例
/// 撑高，不定死 2:3；宽高比从缓存图量得（image.size），
/// 未载入前按 2:3 占位，钳制在 2:3～16:9 之间，无封面
/// 固定 2:3。只供片库瀑布流用；CoverFrame 不动（站源、
/// 历史、搜索三处共用，仍要 2:3 定死防串格）。
/// 量比与 CoverImageView 共用同一份缓存图（在途请求
/// 合并，不会重复下载）；量到比之前先复位 2:3，格子
/// 复用时不留旧图的比例。
struct VariableCoverFrame: View {
    let coverURL: String
    var cornerRadius: CGFloat = 10

    @State private var aspectRatio: CGFloat = 2.0 / 3.0

    var body: some View {
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(.quaternary)
                    if coverURL.isEmpty {
                        Image(systemName: "play.rectangle.on.rectangle")
                            .foregroundStyle(.secondary)
                    } else {
                        CoverImageView(url: URL(string: coverURL))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .task(id: coverURL) { await measure() }
    }

    @MainActor
    private func measure() async {
        aspectRatio = 2.0 / 3.0
        guard let url = URL(string: coverURL), !coverURL.isEmpty else { return }
        if let cached = CoverImageCache.shared.image(for: url) {
            apply(cached)
            return
        }
        if let loaded = await CoverImageCache.shared.load(
            url: url, maxPixelSize: 512
        ), !Task.isCancelled {
            apply(loaded)
        }
    }

    private func apply(_ image: UIImage) {
        guard image.size.height > 0 else { return }
        let ratio = image.size.width / image.size.height
        aspectRatio = min(max(ratio, 2.0 / 3.0), 16.0 / 9.0)
    }
}
