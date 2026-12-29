import SwiftUI

// MARK: - 弹幕偏好（build262 密度/自动适配/重试）

/// 弹幕偏好：字段、默认值与取值范围与 Flutter
/// PlaybackPreferences 的 danmaku 一组逐项一致，落盘
/// danmaku.json（键名同 Flutter 的 JSON 名），首次启动从
/// 旧版用户设置的 playback 子对象种子。
@MainActor
final class DanmakuPreferencesStore: ObservableObject {
@Published var enabled: Bool { didSet { save()}}
@Published var scale: Double { didSet { save()}}
@Published var colorValue: Int { didSet { save()}}
@Published var opacity: Double { didSet { save()}}
@Published var bold: Bool { didSet { save()}}
@Published var stroke: Double { didSet { save()}}
@Published var shadow: Double { didSet { save()}}
@Published var coverage: String { didSet { save()}}
@Published var speed: Double { didSet { save()}}
@Published var merge: String { didSet { save()}}
@Published var words: [String] { didSet { save()}}
/// 密度（build262）：0.1–1 同屏弹幕比例，
/// 渲染层按稳定哈希抽稀+同屏上限真生效
@Published var density: Double { didSet { save()}}
/// 自动适配（build262）：当前源无弹幕/为空时
/// 按剧名+季集调自部署 danmu 服务 match→comment
@Published var autoEnabled: Bool { didSet { save()}}
/// 服务地址预填老板自部署（可改）；TOKEN 留空
/// 本机存储（UserDefaults，不进 danmaku.json
/// 备份、不进同步、不进公开仓），设置里手填
@Published var autoServiceURL: String { didSet { save()}}
@Published var autoToken: String {
didSet {
UserDefaults.standard.set(
autoToken, forKey: Self.autoTokenKey)
}
}
/// 时间偏移秒（build262，可调±，自动弹幕生效）
@Published var autoOffsetSeconds: Double { didSet { save()}}

static let autoTokenKey = "lvguo.danmaku.autoToken"
static let defaultAutoServiceURL =
"https://lvguo-sync.go.altare.global/danmu"

private let file: URL
private var loading = true

static let colors: [Int] = [
0xFFFF_FFFF, 0xFFFF_E066, 0xFF66_E0FF, 0xFFFF_8FB8, 0xFF8C_F08C,
]
static let colorLabels = ["白色", "黄色", "青色", "粉色", "绿色"]
static let coverages: [(String, String, Double)] = [
("quarter", "顶部四分之一", 0.25),
("half", "顶部一半", 0.5),
("full", "全部", 1.0),
]
static let merges: [(String, String, Int)] = [
("off", "关闭", 0), ("ten", "10 秒", 10),
("twenty", "20 秒", 20), ("thirty", "30 秒", 30),
]

init(dataDirectory: URL) {
file = dataDirectory.appendingPathComponent("danmaku.json")
var dict = AppData.readJSONDictionary(file)
if dict == nil,
let user = LegacySettingsSeed.userSettings(),
let playback = user["playback"] as? [String: Any] {
dict = playback
}
let source = dict ?? [:]
enabled = source["danmaku"] == nil
? true: JSON.dictBool(source["danmaku"])
scale = Self.clamp(
Self.double(source["danmakuScale"], fallback: 1), 0.6...2.0
)
colorValue = (source["danmakuColor"] as? NSNumber)?.intValue
?? 0xFFFF_FFFF
opacity = Self.clamp(
Self.double(source["danmakuOpacity"], fallback: 1), 0.1...1.0
)
bold = source["danmakuBold"] == nil
? true: JSON.dictBool(source["danmakuBold"])
stroke = Self.clamp(
Self.double(source["danmakuStroke"], fallback: 0), 0...6
)
shadow = Self.clamp(
Self.double(source["danmakuShadow"], fallback: 3), 0...12
)
let storedCoverage = JSON.dictString(source["danmakuCoverage"])
coverage = Self.coverages.contains { $0.0 == storedCoverage}
? storedCoverage: "half"
speed = Self.clamp(
Self.double(source["danmakuSpeed"], fallback: 1), 0.5...2.0
)
let storedMerge = JSON.dictString(source["danmakuMerge"])
merge = Self.merges.contains { $0.0 == storedMerge}
? storedMerge: "ten"
words = Array(JSON.dictStringArray(source["danmakuWords"]).prefix(60))
density = Self.clamp(
Self.double(source["danmakuDensity"], fallback: 1), 0.1...1.0
)
autoEnabled = source["danmakuAutoEnabled"] == nil
? true: JSON.dictBool(source["danmakuAutoEnabled"])
let storedService = JSON.dictString(
source["danmakuAutoServiceURL"])
.trimmingCharacters(in: .whitespaces)
autoServiceURL = storedService.isEmpty
? Self.defaultAutoServiceURL: storedService
autoToken = UserDefaults.standard.string(
forKey: Self.autoTokenKey) ?? ""
autoOffsetSeconds = Self.clamp(
Self.double(source["danmakuAutoOffset"], fallback: 0),
-120...120
)
loading = false
if AppData.readJSONDictionary(file) == nil, dict != nil {
save()
}
}

var coverageFraction: Double {
Self.coverages.first { $0.0 == coverage}?.2 ?? 0.5
}

var mergeSeconds: Int {
Self.merges.first { $0.0 == merge}?.2 ?? 10
}

var color: Color {
Color(argb: UInt32(bitPattern: Int32(truncatingIfNeeded: colorValue)))
}

private static func double(_ value: Any?, fallback: Double) -> Double {
(value as? NSNumber)?.doubleValue ?? fallback
}

private static func clamp(
_ value: Double, _ range: ClosedRange<Double>
) -> Double {
min(max(value, range.lowerBound), range.upperBound)
}

private func save() {
guard !loading else { return }
AppData.writeJSON([
"danmaku": enabled,
"danmakuScale": scale,
"danmakuColor": colorValue,
"danmakuOpacity": opacity,
"danmakuBold": bold,
"danmakuStroke": stroke,
"danmakuShadow": shadow,
"danmakuCoverage": coverage,
"danmakuSpeed": speed,
"danmakuMerge": merge,
"danmakuWords": words,
"danmakuDensity": density,
"danmakuAutoEnabled": autoEnabled,
"danmakuAutoServiceURL": autoServiceURL,
"danmakuAutoOffset": autoOffsetSeconds,
], to: file)
}
}

extension Color {
init(argb value: UInt32) {
self.init(
red: Double((value >> 16) & 0xFF) / 255,
green: Double((value >> 8) & 0xFF) / 255,
blue: Double(value & 0xFF) / 255,
opacity: Double((value >> 24) & 0xFF) / 255
)
}
}

/// 屏蔽词匹配用的归一化，对齐 Flutter normalizedSearchText：
/// 全角转半角、转小写、去掉空白与常见标点。
private let danmakuPunctuation: Set<UnicodeScalar> =
    Set("，。！？、：；·「」『』（）《》“”‘’.,!?:;-_/()[]{}".unicodeScalars)

func normalizedDanmakuText(_ text: String) -> String {
var result = ""
for scalar in text.unicodeScalars {
var value = scalar.value
if value >= 0xFF01 && value <= 0xFF5E {
value -= 0xFEE0
}
if let converted = UnicodeScalar(value) {
result.unicodeScalars.append(converted)
}
}
let stripped = result.lowercased().unicodeScalars.filter { scalar in
if scalar.properties.isWhitespace { return false}
// 标点集静态缓存（批次 D）：旧版每个字符都重扫
// 一遍标点串，整集过滤时是无谓的重复工作
return !danmakuPunctuation.contains(scalar)
}
return String(String.UnicodeScalarView(stripped))
}

// MARK: - 弹幕数据

struct DanmakuItem: Identifiable {
var id: String
var text: String
var timeMS: Int64
var count: Int = 1

var displayText: String {
count > 1 ? "\(text) ×\(count)" : text
}
}

struct DanmakuPage {
var items: [DanmakuItem] = []
var nextMS: Int64 = 0
var total: Int64 = 0
}

/// 一集弹幕的加载与预处理：屏蔽词过滤 + 重复合并，
/// 规则对齐 Flutter DanmakuController。
@MainActor
final class DanmakuController: ObservableObject {
@Published private(set) var items: [DanmakuItem] = []
@Published private(set) var loaded = false
/// items 内容代次（批次 D）：渲染层轨道缓存以此
/// 判断失效，不必每帧对全集求哈希
@Published private(set) var version = 0
private var rawItems: [DanmakuItem] = []

private var loadTask: Task<Void, Never>?
private var processTask: Task<Void, Never>?
/// 整集弹幕总量上限（批次 D 缓存上限）
private static let maxItems = 20000

/// 自动适配上下文（build262）：剧名+集号+本地
/// 时长（预期/实测，0=未知不做时长校验）
struct AutoContext {
var title: String
var episode: Int
var localDuration: Double = 0
}

func load(
provider: ModuleProvider?, task: [String: Any]?,
preferences: DanmakuPreferencesStore,
auto: AutoContext? = nil
) {
loadTask?.cancel()
processTask?.cancel()
items = []
version += 1
// build263：弹幕关直接返回不拉取（旧版本源
// 仍整集拉取+解析，关了也卡起播）
guard preferences.enabled else {
loaded = true
return
}
loaded = false
loadTask = Task { [weak self] in
guard let self else { return}
guard let provider, let task,
let ids = await provider.danmakuIDs(task: task) else {
await self.loadAuto(auto, preferences: preferences)
return
}
var collected: [DanmakuItem] = []
var startMS: Int64 = 0
for _ in 0..<40 {
if Task.isCancelled { return}
guard let page = try? await provider.danmaku(
series: ids.series, video: ids.video,
startMS: startMS, durationMS: 10 * 60 * 1000
) else { break}
collected.append(contentsOf: page.items)
if collected.count >= Self.maxItems {
    collected = Array(collected.prefix(Self.maxItems))
    break
}
if page.nextMS <= startMS || page.items.isEmpty { break}
startMS = page.nextMS
if page.total > 0 && collected.count >= page.total { break}
}
if Task.isCancelled { return }
let words = preferences.words
let mergeSeconds = preferences.mergeSeconds
// 过滤/合并挪出主线程（批次 D 主线程阻塞）：整集
// 逐条归一化+排序在主线程做会卡起播画面
let processed = await Task.detached(priority: .userInitiated) {
    Self.process(collected, words: words, mergeSeconds: mergeSeconds)
}.value
if Task.isCancelled { return }
if collected.isEmpty {
await self.loadAuto(auto, preferences: preferences)
return
}
DiaryStore.shared.add(
"弹幕加载：本源 \(collected.count) 条"
+ (auto.map { "《\($0.title)》第\($0.episode)集" } ?? ""))
self.rawItems = collected
self.items = processed
self.version += 1
self.loaded = true
}
}

/// 自动适配加载（build262）：服务未通/未填
/// TOKEN/匹配不准一律如实日记留痕、不崩、
/// 不显示错弹幕；成功条目同样过屏蔽/合并
private func loadAuto(
_ auto: AutoContext?,
preferences: DanmakuPreferencesStore
) async {
guard let auto, !auto.title.isEmpty, auto.episode > 0
else {
loaded = true
return
}
let fetched = await DanmakuAutoService.fetch(
title: auto.title, episode: auto.episode,
localDuration: auto.localDuration,
preferences: preferences)
if Task.isCancelled { return }
guard let fetched, !fetched.isEmpty else {
rawItems = []
items = []
version += 1
loaded = true
return
}
let words = preferences.words
let mergeSeconds = preferences.mergeSeconds
let processed = await Task.detached(priority: .userInitiated) {
Self.process(fetched, words: words, mergeSeconds: mergeSeconds)
}.value
if Task.isCancelled { return }
rawItems = fetched
items = processed
version += 1
loaded = true
}

func reset() {
loadTask?.cancel()
processTask?.cancel()
items = []
version += 1
rawItems = []
loaded = false
}

/// 屏蔽词/合并窗口改动后按新偏好重跑过滤与合并（不重新取数据）
func reprocess(preferences: DanmakuPreferencesStore) {
guard loaded else { return}
// 后台重跑且可取消（批次 D）：屏蔽词/合并窗口
// 连续改动时旧一轮结果直接丢弃，不回写覆盖
processTask?.cancel()
let raw = rawItems
let words = preferences.words
let mergeSeconds = preferences.mergeSeconds
processTask = Task { [weak self] in
    let processed = await Task.detached(priority: .userInitiated) {
        Self.process(raw, words: words, mergeSeconds: mergeSeconds)
    }.value
    guard let self, !Task.isCancelled else { return }
    self.items = processed
    self.version += 1
}
}

/// 屏蔽词过滤（归一化后包含匹配）+ 时间窗内同文合并计数，
/// 与 Flutter _mergeItems 的口径一致。
nonisolated static func process(
_ source: [DanmakuItem], words: [String], mergeSeconds: Int
) -> [DanmakuItem] {
let blocked = words
.map(normalizedDanmakuText)
.filter {!$0.isEmpty}
let kept = source
.filter { item in
if blocked.isEmpty { return true}
let text = normalizedDanmakuText(item.text)
return !blocked.contains { text.contains($0) }
}
.sorted { $0.timeMS < $1.timeMS}
let window = mergeSeconds * 1000
guard window > 0 else { return kept}
var merged: [DanmakuItem] = []
var slots: [String: Int] = [:]
for item in kept {
if let slot = slots[item.text],
item.timeMS - merged[slot].timeMS <= Int64(window) {
merged[slot].count += 1
} else {
slots[item.text] = merged.count
merged.append(item)
}
}
return merged
}
}

// MARK: - 弹幕渲染层

/// 弹幕滚动渲染：条目在各自 timeMS 出生、从右向左划过，
/// 轨道数由显示区域（coverage）决定，速度/字号/颜色/
/// 透明度/加粗/描边/阴影全部读 DanmakuPreferencesStore，
/// 设置改动即时作用于正在显示的弹幕。
struct DanmakuOverlay: View {
@ObservedObject var engine: PlaybackEngine
@ObservedObject var controller: DanmakuController
@EnvironmentObject private var preferences: DanmakuPreferencesStore

/// 时间插值基准：引擎 currentTime 是低频发布，本地按
/// 播放状态与倍速在两次发布之间插值出平滑时间。
@State private var baseTime: Double = 0
@State private var baseStamp = Date()
@State private var basePlaying = false
@State private var baseRate: Double = 1
/// 轨道分配缓存（批次 D 主线程阻塞）：旧版
/// visibleItems 每帧（30fps）从第一条弹幕扫到
/// 当前位置重算轨道，整集上万条时主线程持续
/// 被占。轨道分配与当前时间无关，只取决于条目
/// 集/轨道数/宽度/字号/速度，算一次缓存复用；
/// 每帧只二分定位可见窗口
@State private var laneCache: [Int] = []
@State private var laneCacheKey = ""

private static let baseTravel: Double = 9 // 秒（速度 1x 时划过全屏）

var body: some View {
GeometryReader { proxy in
let key = laneKey(size: proxy.size)
Group {
if preferences.enabled, !controller.items.isEmpty {
// 暂停时停帧：旧版暂停也 30fps 全量重建
// 最多 40 条带阴影 Text，纯耗主线程/GPU（build263 降载）
TimelineView(.animation(
minimumInterval: 1.0 / 20.0, paused: !basePlaying
)) { context in
ZStack(alignment:.topLeading) {
ForEach(
visibleItems(
at: displayTime(now: context.date),
size: proxy.size,
lanes: laneCacheKey == key ? laneCache : nil
),
id: \.index
) { entry in
danmakuText(entry.item)
.position(x: entry.x, y: entry.y)
}
}
}
}
}
.task(id: key) {
    let items = controller.items
    guard !items.isEmpty else {
        laneCache = []
        laneCacheKey = key
        return
    }
    let count = laneCount(size: proxy.size)
    let width = proxy.size.width
    let scale = preferences.scale
    let speed = preferences.speed
    let lanes = await Task.detached(priority: .userInitiated) {
        Self.computeLanes(
            items: items, laneCount: count,
            width: width, scale: scale, speed: speed
        )
    }.value
    guard !Task.isCancelled else { return }
    laneCache = lanes
    laneCacheKey = key
}
}
.allowsHitTesting(false)
.onChange(of: engine.currentTime) { _, value in
syncBase(time: value)
}
.onChange(of: engine.isPlaying) { _, _ in
syncBase(time: engine.currentTime)
}
.onAppear { syncBase(time: engine.currentTime)}
}

private func syncBase(time: Double) {
baseTime = time
baseStamp = Date()
basePlaying = engine.isPlaying
baseRate = Double(engine.playbackRate)
}

private func displayTime(now: Date) -> Double {
guard basePlaying else { return baseTime}
return baseTime + now.timeIntervalSince(baseStamp) * baseRate
}

private func danmakuText(_ item: DanmakuItem) -> some View {
let fontSize = 16 * preferences.scale
let text = Text(item.displayText)
.font(
.system(
size: fontSize,
weight: preferences.bold ? .bold : .regular
)
)
.foregroundStyle(preferences.color)
.opacity(preferences.opacity)
.lineLimit(1)
.fixedSize()
return ZStack {
if preferences.stroke > 0 {
let offset = preferences.stroke * 0.3
ForEach(0..<4, id: \.self) { corner in
text
.foregroundStyle(.black)
.offset(
x: [offset, -offset, offset, -offset][corner],
y: [offset, offset, -offset, -offset][corner]
)
}
}
text
.shadow(
color:.black.opacity(preferences.shadow > 0 ? 0.55 : 0),
radius: preferences.shadow / 2,
x: 1, y: 1
)
}
}

private struct VisibleEntry {
var index: Int
var item: DanmakuItem
var x: Double
var y: Double
}

private func laneCount(size: CGSize) -> Int {
    let laneHeight = max(26, 16 * preferences.scale * 1.45)
    return max(
        1, Int(size.height * preferences.coverageFraction / laneHeight)
    )
}

private func laneKey(size: CGSize) -> String {
    "\(controller.version)|\(laneCount(size: size))"
        + "|\(Int(size.width))|\(preferences.scale)"
        + "|\(preferences.speed)|\(preferences.coverage)"
}

/// 弹幕文本宽度估算（轨道分配与定位共用同一口径）：
/// ASCII 约 0.6em、其余（汉字/emoji）约 1.05em，
/// 再留描边/加粗余量，宁可估宽不估窄——估窄
/// 是同轨道追尾重叠的来源之一
/// 弹幕宽度缓存：visibleItems 每帧对窗口内每条
/// 逐 scalar 重算宽度，文本不变宽度不变，缓存后
/// 每帧只查表。键带字号倍率，容量封顶防长集膨胀
nonisolated private static let widthCacheLock = NSLock()
private static var widthCache: [String: Double] = [:]

nonisolated private static func textWidth(
    _ text: String, scale: Double
) -> Double {
    let cacheKey = "\(scale)|\(text)"
    widthCacheLock.lock()
    if let cached = widthCache[cacheKey] {
        widthCacheLock.unlock()
        return cached
    }
    widthCacheLock.unlock()
    var em = 0.0
    for scalar in text.unicodeScalars {
        if scalar == " " {
            em += 0.35
        } else if scalar.isASCII {
            em += 0.6
        } else {
            em += 1.05
        }
    }
    let width = em * 16 * scale + 16
    widthCacheLock.lock()
    if widthCache.count > 4096 { widthCache.removeAll() }
    widthCache[cacheKey] = width
    widthCacheLock.unlock()
    return width
}

/// 轨道占用状态：上一条的出生时刻与宽度。
/// 防重叠要同时满足两条（长弹幕像素速度更快，
/// 只保证「尾巴进屏」不够，后条会中途追尾）：
/// 1. 入口间隔：前条尾巴完全进屏并留间隙后，
///    后条头部才能进屏；
/// 2. 追尾间隔：前条离屏时刻，后条头部仍在
///    屏内右侧留间隙（等价于全程不追上）。
private struct LaneState {
    var lastBirthMS = -Double.greatestFiniteMagnitude
    var lastWidth = 0.0
}

/// 为一条弹幕挑轨道：挑不到返回 -1（丢弃该条，
/// 宁可少显示也不重叠；旧版哈希硬塞必重叠）
nonisolated private static func assignLane(
    birthMS: Double, width textW: Double,
    screenWidth: Double, travel: Double,
    lanes: inout [LaneState]
) -> Int {
    let gap = 24.0 // 同轨道前后最小像素间隙
    for candidate in lanes.indices {
        let state = lanes[candidate]
        if state.lastBirthMS == -Double.greatestFiniteMagnitude {
            lanes[candidate] = LaneState(
                lastBirthMS: birthMS, lastWidth: textW
            )
            return candidate
        }
        let delta = (birthMS - state.lastBirthMS) / 1000
        // 入口：前条尾巴进屏 gap 像素所需时间
        let entryNeed = travel
            * (state.lastWidth + gap) / (screenWidth + state.lastWidth)
        // 追尾：前条离屏时后条头部距左缘 >= gap
        let catchNeed = travel
            * (textW + gap) / (screenWidth + textW)
        if delta >= max(entryNeed, catchNeed) + 0.15 {
            lanes[candidate] = LaneState(
                lastBirthMS: birthMS, lastWidth: textW
            )
            return candidate
        }
    }
    return -1
}

/// 全集轨道分配：按出生顺序贪心放进满足入口+
/// 追尾双间隔的轨道；全满的条目记 -1 不显示
nonisolated private static func computeLanes(
    items: [DanmakuItem], laneCount: Int,
    width: Double, scale: Double, speed: Double
) -> [Int] {
    let travel = baseTravel / speed
    var states = Array(repeating: LaneState(), count: laneCount)
    var lanes: [Int] = []
    lanes.reserveCapacity(items.count)
    for item in items {
        lanes.append(assignLane(
            birthMS: Double(item.timeMS),
            width: textWidth(item.displayText, scale: scale),
            screenWidth: width, travel: travel, lanes: &states
        ))
    }
    return lanes
}

private func visibleItems(
at time: Double, size: CGSize, lanes: [Int]?
) -> [VisibleEntry] {
let travel = Self.baseTravel / preferences.speed
let nowMS = time * 1000
let laneHeight = max(26, 16 * preferences.scale * 1.45)
let count = laneCount(size: size)
let items = controller.items
// 条目按 timeMS 排序（process 保证）：二分定位
// 可见窗口起点，只扫窗口内条目（批次 D）
var low = 0
var high = items.count
let windowStart = nowMS - travel * 1000
while low < high {
    let mid = (low + high) / 2
    if Double(items[mid].timeMS) < windowStart {
        low = mid + 1
    } else {
        high = mid
    }
}
// 缓存未就绪（首帧/刚旋转）时窗口内临时贪心
// 分配，缓存算好后下一帧切回全集口径
var laneStates = Array(repeating: LaneState(), count: count)
var entries: [VisibleEntry] = []
let densityCap = max(5, Int(40 * preferences.density))
for index in low..<items.count {
    let item = items[index]
    if Double(item.timeMS) > nowMS { break }
    // 密度抽稀（build262）：稳定哈希决定去留，
    // 同一条弹幕每帧判定一致不闪烁
    if preferences.density < 1 {
        var hash: UInt64 = 1469598103934665603
        for byte in item.id.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        if Double(hash % 1000) / 1000 >= preferences.density {
            continue
        }
    }
    let age = (nowMS - Double(item.timeMS)) / 1000
    let textWidth = Self.textWidth(
        item.displayText, scale: preferences.scale
    )
    let lane: Int
    if let lanes, index < lanes.count {
        lane = lanes[index]
    } else {
        lane = Self.assignLane(
            birthMS: Double(item.timeMS), width: textWidth,
            screenWidth: size.width, travel: travel,
            lanes: &laneStates
        )
    }
    // 轨道全满被丢弃的条目不显示，防重叠
    if lane < 0 || lane >= count { continue }
    let progress = age / travel
    let x = size.width + textWidth / 2
        - progress * (size.width + textWidth)
    let y = laneHeight * (Double(lane) + 0.5)
    entries.append(VisibleEntry(index: index, item: item, x: x, y: y))
    if entries.count >= densityCap { break }
}
return entries
}
}

// MARK: - 弹幕设置表单

/// 弹幕设置表单：与 Flutter DanmakuSettings 逐项对齐，
/// 「我的 → 弹幕」页与播放设置面板共用同一份。
struct DanmakuSettingsForm: View {
@EnvironmentObject private var preferences: DanmakuPreferencesStore
@State private var showWords = false

var body: some View {
Group {
section("外观")
sliderRow(
"字号", subtitle: "相对默认字号的比例",
value: $preferences.scale, range: 0.6...2.0, step: 0.1
) { "\(Int(($0 * 100).rounded()))%"}
colorChips
sliderRow(
"透明度", subtitle: "调低后弹幕更透，不挡画面",
value: $preferences.opacity, range: 0.1...1.0, step: 0.05
) { "\(Int(($0 * 100).rounded()))%"}
Toggle(isOn: $preferences.bold) {
VStack(alignment:.leading, spacing: 2) {
Text("加粗")
Text("加粗的字在亮背景上更清楚")
.font(.caption)
.foregroundStyle(.secondary)
}
}
sliderRow(
"描边", subtitle: preferences.stroke == 0
? "关闭": "描边越粗字越突出",
value: $preferences.stroke, range: 0...6, step: 0.5
) { $0 == 0 ? "关闭" : String(format: "%.1f", $0)}
sliderRow(
"阴影", subtitle: preferences.shadow == 0
? "关闭": "阴影越浓字越清晰",
value: $preferences.shadow, range: 0...12, step: 1
) { $0 == 0 ? "关闭" : String(format: "%.1f", $0)}
section("滚动")
sliderRow(
"滚动速度", subtitle: "弹幕划过屏幕的快慢",
value: $preferences.speed, range: 0.5...2.0, step: 0.1
) { String(format: "%.1fx", $0)}
section("合并重复")
Text(
preferences.mergeSeconds == 0
? "关闭时每条弹幕单独滚动。"
: "时间相近、文字完全相同的弹幕并成一条，后面标上出现的次数。"
)
.font(.footnote)
.foregroundStyle(.secondary)
chipRow(
options: DanmakuPreferencesStore.merges.map { ($0.0, $0.1)},
selection: $preferences.merge
)
section("显示区域")
chipRow(
options: DanmakuPreferencesStore.coverages
.map { ($0.0, $0.1)},
selection: $preferences.coverage
)
section("密度")
sliderRow(
"弹幕密度", subtitle: "同屏弹幕多少，调低更清爽",
value: $preferences.density, range: 0.1...1.0, step: 0.1
) { "\(Int(($0 * 100).rounded()))%"}
section("自动适配")
Toggle(isOn: $preferences.autoEnabled) {
VStack(alignment:.leading, spacing: 2) {
Text("弹幕自动适配")
Text("当前源没有弹幕时，按剧名和集数到自部署弹幕服务匹配；匹配不准不显示，不会串剧")
.font(.caption)
.foregroundStyle(.secondary)
}
}
Text("服务地址已预填自部署弹幕服务。TOKEN 需手动填入，只保存在本机，不进同步、不进备份；没填 TOKEN 时自动适配不工作并在日记留痕。")
.font(.footnote)
.foregroundStyle(.secondary)
TextField("服务地址", text: $preferences.autoServiceURL)
.textInputAutocapitalization(.never)
.autocorrectionDisabled()
.keyboardType(.URL)
SecureField("TOKEN（本机保存）", text: $preferences.autoToken)
.textInputAutocapitalization(.never)
.autocorrectionDisabled()
sliderRow(
"时间偏移", subtitle: "自动弹幕整体提前/延后，正数延后",
value: $preferences.autoOffsetSeconds,
range: -30...30, step: 0.5
) { String(format: "%+.1f 秒", $0)}
section("屏蔽词")
Text(
preferences.words.isEmpty
? "没有屏蔽词，含屏蔽词的弹幕会直接不显示。"
: "已屏蔽 \(preferences.words.count) 个词："
+ preferences.words.joined(separator: "、")
)
.font(.footnote)
.foregroundStyle(.secondary)
Button {
showWords = true
} label: {
Label("管理屏蔽词", systemImage: "line.3.horizontal.decrease.circle")
}
.buttonStyle(.glass)
}
.sheet(isPresented: $showWords) {
DanmakuWordsEditor()
.solidSheet()
}
}

private func section(_ title: String) -> some View {
Text(title)
.font(.subheadline.weight(.bold))
.padding(.top, 8)
}

private func sliderRow(
_ title: String, subtitle: String,
value: Binding<Double>, range: ClosedRange<Double>, step: Double,
label: @escaping (Double) -> String
) -> some View {
VStack(alignment:.leading, spacing: 2) {
HStack {
Text(title)
Spacer()
Text(label(value.wrappedValue))
.foregroundStyle(.secondary)
.font(.callout)
}
Text(subtitle)
.font(.caption)
.foregroundStyle(.secondary)
Slider(value: value, in: range, step: step)
}
}

private var colorChips: some View {
// 流式换行（核验修复）：5 颗 chip 自然宽合计约
// 400pt，单行 HStack 在表单宽内溢出、末颗被挤出
// 屏外点不到。改自适应网格：放得下几颗排几颗、
// 其余换行，5 颗全可见可点；44pt 热区不变
LazyVGrid(
columns: [GridItem(.adaptive(minimum: 68), spacing: 6)],
alignment: .leading, spacing: 6
) {
ForEach(
Array(DanmakuPreferencesStore.colors.enumerated()),
id: \.offset
) { index, value in
Button {
preferences.colorValue = value
} label: {
HStack(spacing: 6) {
Circle()
.fill(Color(argb: UInt32(
bitPattern: Int32(
truncatingIfNeeded: value
)
)))
.frame(width: 14, height: 14)
.overlay(Circle().stroke(.secondary.opacity(0.4)))
Text(DanmakuPreferencesStore.colorLabels[index])
.font(.callout)
.lineLimit(1)
}
// 命中域扩到 44pt 高（旧版内边距撑出约 32pt，
// 低于 HIG 最小命中、相邻 chips 易误点）；宽撑满
// 网格格（≥68pt），玻璃底与热区同宽不溢出格外
.frame(maxWidth: .infinity, minHeight: 44)
.padding(.horizontal, 6)
.contentShape(Rectangle())
}
.buttonStyle(.glass)
.overlay(
Capsule().stroke(
preferences.colorValue == value
? Color.accentColor:.clear,
lineWidth: 1.5
)
)
}
}
}

private func chipRow(
options: [(String, String)], selection: Binding<String>
) -> some View {
HStack(spacing: 8) {
ForEach(options, id: \.0) { option in
Button {
selection.wrappedValue = option.0
} label: {
// 命中域扩到 44x44（旧版玻璃胶囊约 32-36pt 高）
Text(option.1)
.frame(minWidth: 44, minHeight: 44)
.padding(.horizontal, 6)
.contentShape(Rectangle())
}
.buttonStyle(.glass)
.overlay(
Capsule().stroke(
selection.wrappedValue == option.0
? Color.accentColor:.clear,
lineWidth: 1.5
)
)
}
}
}
}

/// 屏蔽词管理：与 Flutter 的屏蔽词对话框同规则——
/// 单词 ≤40 字、总数 ≤60、按归一化文本去重。
struct DanmakuWordsEditor: View {
@EnvironmentObject private var preferences: DanmakuPreferencesStore
@Environment(\.dismiss) private var dismiss
@State private var draft: [String] = []
@State private var input = ""
@State private var error: String?

var body: some View {
NavigationStack {
Form {
Section {
HStack {
TextField("输入要屏蔽的词", text: $input)
.onSubmit(add)
Button("添加", action: add)
.disabled(
input.trimmingCharacters(
in:.whitespaces
).isEmpty
)
}
if let error {
Text(error)
.font(.footnote)
.foregroundStyle(.red)
}
}
Section {
if draft.isEmpty {
Text("还没有屏蔽词")
.foregroundStyle(.secondary)
} else {
ForEach(draft, id: \.self) { word in
HStack {
Text(word)
Spacer()
Button(role:.destructive) {
draft.removeAll { $0 == word}
} label: {
Image(systemName: "trash")
}
}
}
}
}
}
.navigationTitle("弹幕屏蔽词")
.navigationBarTitleDisplayMode(.inline)
.toolbar {
ToolbarItem(placement:.cancellationAction) {
Button("取消") { dismiss()}
}
ToolbarItem(placement:.confirmationAction) {
Button("保存") {
preferences.words = draft
dismiss()
}
}
}
.onAppear { draft = preferences.words}
}
// 旧 Material 背景已撤（修复轮 15，G1）：让 iOS 26 系统玻璃接管 sheet 呈现
}

private func add() {
let word = input.trimmingCharacters(in:.whitespaces)
guard !word.isEmpty else { return }
if word.count > 40 {
error = "单个屏蔽词最多 40 个字"
return
}
let key = normalizedDanmakuText(word)
if key.isEmpty {
error = "只有标点或空格的词无法匹配弹幕"
return
}
if draft.contains(where: { normalizedDanmakuText($0) == key}) {
error = "这个词已经在列表里了"
return
}
if draft.count >= 60 {
error = "最多只能添加 60 个屏蔽词"
return
}
draft.append(word)
input = ""
error = nil
}
}


// MARK: - 弹幕自动适配服务（build262）

/// 自部署 danmu 服务客户端：POST
/// {服务}/{TOKEN}/api/v2/match {fileName} →
/// GET .../comment/{episodeId}?format=json&
/// duration=true。匹配阈值90不准不显示；
/// 时长偏差>3%线性缩放（比例离谱放弃）；
/// 偏移可调；匹配缓存18天、失败负缓存1天；
/// 全程日记留痕，服务未通如实记、不崩。
/// TOKEN 只拼进请求路径，绝不进日记/日志。
enum DanmakuAutoService {
    private static let cacheKey = "lvguo.danmaku.autoCache.v1"
    private static let lock = NSLock()

    @MainActor
    static func fetch(
        title: String, episode: Int,
        localDuration: Double,
        preferences: DanmakuPreferencesStore
    ) async -> [DanmakuItem]? {
        let label = "《\(title)》第\(episode)集"
        guard preferences.enabled else {
            DiaryStore.shared.add(
                "弹幕自动适配跳过：弹幕开关关 \(label)")
            return nil
        }
        guard preferences.autoEnabled else {
            DiaryStore.shared.add(
                "弹幕自动适配跳过：自动适配开关关 \(label)")
            return nil
        }
        let token = preferences.autoToken
            .trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty else {
            DiaryStore.shared.add(
                "弹幕自动适配未启用：TOKEN 未填（设置-播放设置-弹幕设置里填，本机保存）\(label)")
            return nil
        }
        let base = preferences.autoServiceURL
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(
                in: CharacterSet(charactersIn: "/"))
        guard let baseURL = URL(string: base),
              baseURL.scheme == "https"
                || baseURL.scheme == "http" else {
            DiaryStore.shared.add(
                "弹幕自动适配失败：服务地址无效 \(label)")
            return nil
        }
        // build263：偏好值在主线程摘出后，match/
        // comment 请求与整集 JSON 解析（上限
        // 20000 条）全挪 detached，不占主线程
        // 卡起播/切集；取消经 handler 传给
        // detached 任务，URLSession 随之取消
        let offset = preferences.autoOffsetSeconds
        let work = Task.detached(priority: .utility) {
            await fetchDetached(
                title: title, episode: episode,
                localDuration: localDuration,
                baseURL: baseURL, token: token,
                offset: offset, label: label)
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static func fetchDetached(
        title: String, episode: Int,
        localDuration: Double,
        baseURL: URL, token: String,
        offset: Double, label: String
    ) async -> [DanmakuItem]? {
        let season = seasonNumber(in: title) ?? 1
        let cacheId = SharedLibrary.normalizeTitle(title)
            + "|S\(season)E\(episode)"
        // 匹配缓存：正18天/负1天
        if let cached = readCache(cacheId) {
            if cached.negative {
                DiaryStore.shared.add(
                    "弹幕自动适配负缓存命中（1天内不重试）\(label)")
                return nil
            }
            DiaryStore.shared.add(
                "弹幕自动适配匹配缓存命中：\(cached.animeTitle) \(cached.episodeTitle) \(label)")
            return await fetchComments(
                baseURL: baseURL, token: token,
                episodeId: cached.episodeId,
                animeTitle: cached.animeTitle,
                episodeTitle: cached.episodeTitle,
                label: label, localDuration: localDuration,
                offset: offset)
        }
        // match
        let fileName = "\(title) S\(pad(season))E\(pad(episode))"
        let matchURL = baseURL
            .appendingPathComponent(token)
            .appendingPathComponent("api/v2/match")
        var request = URLRequest(url: matchURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: ["fileName": fileName])
        let matchDict: [String: Any]
        do {
            let (data, response) = try await URLSession.shared
                .data(for: request)
            let code = (response as? HTTPURLResponse)?
                .statusCode ?? 0
            guard code == 200,
                  let dict = try? JSONSerialization.jsonObject(
                      with: data) as? [String: Any] else {
                DiaryStore.shared.add(
                    "弹幕自动适配服务未通：match HTTP \(code) \(label)")
                writeCache(cacheId, negative: true)
                return nil
            }
            matchDict = dict
        } catch {
            DiaryStore.shared.add(
                "弹幕自动适配服务未通：match \(error.localizedDescription) \(label)")
            writeCache(cacheId, negative: true)
            return nil
        }
        let matches = matchDict["matches"] as? [[String: Any]] ?? []
        guard JSON.dictBool(matchDict["isMatched"]),
              let match = matches.first else {
            DiaryStore.shared.add(
                "弹幕自动适配无匹配：\(label)（负缓存1天）")
            writeCache(cacheId, negative: true)
            return nil
        }
        let animeTitle = JSON.dictString(match["animeTitle"])
        let episodeTitle = JSON.dictString(match["episodeTitle"])
        let episodeId = JSON.dictInt64(match["episodeId"])
        guard episodeId > 0 else {
            DiaryStore.shared.add(
                "弹幕自动适配放弃：匹配无 episodeId \(label)")
            writeCache(cacheId, negative: true)
            return nil
        }
        let score = matchScore(
            queryTitle: title, querySeason: seasonNumber(in: title),
            queryEpisode: episode,
            animeTitle: animeTitle, episodeTitle: episodeTitle)
        guard score >= 90 else {
            DiaryStore.shared.add(
                "弹幕自动适配放弃：匹配分\(score)<90不准不显示 候选「\(animeTitle) \(episodeTitle)」\(label)（负缓存1天）")
            writeCache(cacheId, negative: true)
            return nil
        }
        DiaryStore.shared.add(
            "弹幕自动适配匹配命中：\(animeTitle) \(episodeTitle) 分\(score) \(label)")
        writeCache(
            cacheId, negative: false, episodeId: episodeId,
            animeTitle: animeTitle, episodeTitle: episodeTitle)
        return await fetchComments(
            baseURL: baseURL, token: token,
            episodeId: episodeId, animeTitle: animeTitle,
            episodeTitle: episodeTitle, label: label,
            localDuration: localDuration,
            offset: offset)
    }

    private static func fetchComments(
        baseURL: URL, token: String, episodeId: Int64,
        animeTitle: String, episodeTitle: String,
        label: String, localDuration: Double, offset: Double
    ) async -> [DanmakuItem]? {
        var components = URLComponents(
            url: baseURL.appendingPathComponent(token)
                .appendingPathComponent(
                    "api/v2/comment/\(episodeId)"),
            resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "duration", value: "true"),
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        do {
            let (data, response) = try await URLSession.shared
                .data(for: request)
            let code = (response as? HTTPURLResponse)?
                .statusCode ?? 0
            guard code == 200,
                  let dict = try? JSONSerialization.jsonObject(
                      with: data) as? [String: Any],
                  let comments = dict["comments"]
                      as? [[String: Any]] else {
                DiaryStore.shared.add(
                    "弹幕自动适配服务未通：comment HTTP \(code) \(label)")
                return nil
            }
            let remoteDuration = (dict["videoDuration"]
                as? NSNumber)?.doubleValue ?? 0
            // 时长对齐：偏差>3%线性缩放，比例离谱放弃
            var scale = 1.0
            var alignNote = "时长未校验"
            if localDuration > 60, remoteDuration > 60 {
                let ratio = localDuration / remoteDuration
                let deviation = abs(ratio - 1)
                if deviation > 0.03 {
                    guard ratio > 0.5, ratio < 2 else {
                        DiaryStore.shared.add(
                            "弹幕自动适配放弃：时长偏差过大 本地\(Int(localDuration))秒/弹幕源\(Int(remoteDuration))秒 \(label)")
                        return nil
                    }
                    scale = ratio
                    alignNote = "时长偏差\(Int(deviation * 100))%已缩放"
                } else {
                    alignNote = "时长偏差\(Int(deviation * 100))%内"
                }
            }
            var items: [DanmakuItem] = []
            items.reserveCapacity(min(comments.count, 20000))
            for (index, comment) in comments.enumerated() {
                guard items.count < 20000 else { break }
                let text = JSON.dictString(comment["m"])
                    .trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                let p = JSON.dictString(comment["p"])
                let seconds = Double(
                    p.split(separator: ",").first ?? "") ?? -1
                guard seconds >= 0 else { continue }
                let adjusted = seconds * scale + offset
                guard adjusted >= 0 else { continue }
                items.append(DanmakuItem(
                    id: "auto-\(episodeId)-\(index)",
                    text: String(text.prefix(120)),
                    timeMS: Int64(adjusted * 1000)))
            }
            DiaryStore.shared.add(
                "弹幕自动适配加载：\(animeTitle) \(episodeTitle) \(items.count)条 \(alignNote) 偏移\(String(format: "%+.1f", offset))秒 \(label)")
            return items.isEmpty ? nil : items
        } catch {
            DiaryStore.shared.add(
                "弹幕自动适配服务未通：comment \(error.localizedDescription) \(label)")
            return nil
        }
    }

    /// 匹配打分（原型口径）：规范化全等100/包含70，
    /// 季一致+10不一致-40，集号一致+5不一致-50，
    /// 特别篇/番外/预告候选-60。阈值90
    static func matchScore(
        queryTitle: String, querySeason: Int?,
        queryEpisode: Int, animeTitle: String,
        episodeTitle: String
    ) -> Int {
        let q = SharedLibrary.normalizeTitle(queryTitle)
        let c = SharedLibrary.normalizeTitle(animeTitle)
        guard !q.isEmpty, !c.isEmpty else { return 0 }
        var score = q == c ? 100
            : (c.contains(q) || q.contains(c) ? 70 : 0)
        if let querySeason,
           let candSeason = seasonNumber(in: animeTitle) {
            score += querySeason == candSeason ? 10 : -40
        }
        if let candEpisode = episodeNumber(in: episodeTitle) {
            score += candEpisode == queryEpisode ? 5 : -50
        }
        let special = ["特别篇", "番外", "ova", "oad", "预告", "花絮"]
        let candLower = animeTitle.lowercased()
        let queryLower = queryTitle.lowercased()
        if special.contains(where: { candLower.contains($0) }),
           !special.contains(where: { queryLower.contains($0) }) {
            score -= 60
        }
        return score
    }

    static func seasonNumber(in title: String) -> Int? {
        if let range = title.range(
            of: "第([0-9]+)[季部]",
            options: .regularExpression) {
            let digits = title[range].filter { $0.isNumber }
            return Int(digits)
        }
        let chinese: [Character: Int] = [
            "一": 1, "二": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
        ]
        if let range = title.range(
            of: "第([一二三四五六七八九十])[季部]",
            options: .regularExpression) {
            return title[range].compactMap { chinese[$0] }.first
        }
        if let range = title.lowercased().range(
            of: "season\\s*([0-9]+)|s([0-9]{1,2})e[0-9]+",
            options: .regularExpression) {
            let digits = title.lowercased()[range]
                .filter { $0.isNumber }
            return Int(digits)
        }
        return nil
    }

    static func episodeNumber(in text: String) -> Int? {
        if let range = text.range(
            of: "第\\s*([0-9]+)\\s*[集话話]",
            options: .regularExpression) {
            return Int(text[range].filter { $0.isNumber })
        }
        if let range = text.lowercased().range(
            of: "e([0-9]{1,4})\\b",
            options: .regularExpression) {
            return Int(
                text.lowercased()[range].filter { $0.isNumber })
        }
        return nil
    }

    private static func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    private struct CacheEntry {
        var negative: Bool
        var episodeId: Int64 = 0
        var animeTitle: String = ""
        var episodeTitle: String = ""
    }

    private static func readCache(_ id: String) -> CacheEntry? {
        lock.lock(); defer { lock.unlock() }
        guard let dict = loadCacheLocked()[id]
            as? [String: Any] else { return nil }
        let at = (dict["at"] as? NSNumber)?.doubleValue ?? 0
        let negative = JSON.dictBool(dict["negative"])
        let ttl: Double = negative
            ? 86_400 : 18 * 86_400
        guard Date().timeIntervalSince1970 - at < ttl
        else { return nil }
        return CacheEntry(
            negative: negative,
            episodeId: JSON.dictInt64(dict["episodeId"]),
            animeTitle: JSON.dictString(dict["animeTitle"]),
            episodeTitle: JSON.dictString(dict["episodeTitle"]))
    }

    private static func writeCache(
        _ id: String, negative: Bool, episodeId: Int64 = 0,
        animeTitle: String = "", episodeTitle: String = ""
    ) {
        lock.lock(); defer { lock.unlock() }
        var root = loadCacheLocked()
        // 封顶防膨胀：超500条清最旧一半
        if root.count > 500 {
            let sorted = root.sorted {
                (($0.value as? [String: Any])?["at"]
                    as? NSNumber)?.doubleValue ?? 0
                    < (($1.value as? [String: Any])?["at"]
                        as? NSNumber)?.doubleValue ?? 0
            }
            for (key, _) in sorted.prefix(root.count / 2) {
                root.removeValue(forKey: key)
            }
        }
        root[id] = [
            "negative": negative,
            "episodeId": episodeId,
            "animeTitle": animeTitle,
            "episodeTitle": episodeTitle,
            "at": Date().timeIntervalSince1970,
        ]
        if let data = try? JSONSerialization.data(
            withJSONObject: root),
           let text = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(text, forKey: cacheKey)
        }
    }

    private static func loadCacheLocked() -> [String: Any] {
        guard let text = UserDefaults.standard.string(
            forKey: cacheKey),
              let data = text.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(
                  with: data) as? [String: Any]
        else { return [:] }
        return dict
    }
}
