import ImageIO
import SwiftUI
import UIKit

/// 封面加载器（修复轮 15，F1）：替换四处系统 AsyncImage。
/// AsyncImage 只有 URLCache 磁盘缓存、无内存缓存、无按
/// 显示尺寸降采样，列表滚动时格子复用即重载、整块跳图、
/// 大图全尺寸解码吃内存与帧率——是滚动不跟手的最大
/// 单一来源。本加载器：NSCache 内存缓存（按 URL 键）+
/// 后台队列经 ImageIO 按目标像素降采样解码 + 载入淡入；
/// 磁盘层仍走 URLSession 默认的 URLCache，与「清理
/// 缓存」（StorageService.clearCache 一并清本缓存）
/// 口径对齐。占位与 coverBlur 修饰行为由调用点保持。
final class CoverImageCache {
    static let shared = CoverImageCache()

    private let cache = NSCache<NSURL, UIImage>()

    private init() {
        cache.countLimit = 300
        cache.totalCostLimit = 64 << 20
    }

    /// 清空内存缓存（「清理缓存」调用；磁盘层 URLCache
    /// 由 StorageService.clearCache 一并处理）
    static func clear() {
        shared.cache.removeAllObjects()
    }

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    private func store(_ image: UIImage, for url: URL) {
        let cost = Int(
            image.size.width * image.size.height
                * image.scale * image.scale * 4
        )
        cache.setObject(image, forKey: url as NSURL, cost: cost)
    }

    /// 取图：命中缓存直接返回；未命中走网络 + 降采样，
    /// 结果回填缓存。预取与视图加载共用同一条路
    func load(url: URL, maxPixelSize: CGFloat) async -> UIImage? {
        if let cached = image(for: url) {
            return cached
        }
        let loaded = await Task.detached(priority: .utility) {
            () -> UIImage? in
            guard let (data, _) = try? await URLSession.shared.data(from: url)
            else { return nil }
            return Self.downsampledImage(data: data, maxPixelSize: maxPixelSize)
        }.value
        if let loaded {
            store(loaded, for: url)
        }
        return loaded
    }

    /// 预取（修复轮 15，F4）：可见区外的封面先入缓存，
    /// 快滑时不再白格等网络
    static func prefetch(urls: [URL]) {
        for url in urls where shared.image(for: url) == nil {
            Task.detached(priority: .background) {
                _ = await shared.load(url: url, maxPixelSize: 512)
            }
        }
    }

    /// ImageIO 降采样解码：只解到目标像素尺寸，
    /// 不把原图全尺寸搬进内存
    static func downsampledImage(
        data: Data, maxPixelSize: CGFloat
    ) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(
            data as CFData, sourceOptions as CFDictionary
        ) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, thumbOptions as CFDictionary
        ) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgImage)
    }
}

/// 封面图视图：未载入时显示占位图标（与旧 AsyncImage
/// 的 default 阶段一致），网络载入完成淡入；命中缓存
/// 直接显示、不淡入（避免滚动复用时反复闪烁）
struct CoverImageView: View {
    let url: URL?
    var maxPixelSize: CGFloat = 512

    @State private var image: UIImage?
    @State private var fadedIn = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .opacity(fadedIn ? 1 : 0)
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url) { await load() }
    }

    @MainActor
    private func load() async {
        guard let url else { return }
        if let cached = CoverImageCache.shared.image(for: url) {
            image = cached
            fadedIn = true
            return
        }
        fadedIn = false
        let loaded = await CoverImageCache.shared.load(
            url: url, maxPixelSize: maxPixelSize
        )
        guard !Task.isCancelled, let loaded else { return }
        image = loaded
        withAnimation(.easeOut(duration: 0.25)) {
            fadedIn = true
        }
    }
}
