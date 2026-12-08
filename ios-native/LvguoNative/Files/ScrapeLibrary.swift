import Foundation

// MARK: - 刮削片库（修复轮 27，用户定案）
//
// 文件源按文件夹刮削成片库：递归读文件名（只读名、
// 不动文件）→ 清洗解析剧名/季/集 → TMDB 主源 +
// Bangumi 补动漫双源匹配封面与剧集信息 → 入库供
// 首页文件源页呈海报墙（爆米花式）。匹配可手动纠
// 错改绑（见 LibraryViews 的重新匹配）。TMDB 需
// 用户自填免费 API Key（片库设置里可加多个，按顺序
// 尝试，见 SettingsStore.tmdbApiKeys），没填或不通时
// 自动只走 Bangumi，不卡死刮削。

/// 片库里的一集：元数据标题 + 绑定的云盘文件定位符
struct ScrapedEpisode: Identifiable, Equatable {
var season: Int = 1
var number: Int = 0
var title: String = ""
var fileName: String = ""
var fileRef: String = ""

var id: String { fileRef}

func toJSON() -> [String: Any] {
[
"season": season, "number": number, "title": title,
"fileName": fileName, "fileRef": fileRef,
]
}

static func fromJSON(_ dict: [String: Any]) -> ScrapedEpisode {
var episode = ScrapedEpisode()
episode.season = JSON.dictInt(dict["season"])
if episode.season <= 0 { episode.season = 1}
episode.number = JSON.dictInt(dict["number"])
episode.title = JSON.dictString(dict["title"])
episode.fileName = JSON.dictString(dict["fileName"])
episode.fileRef = JSON.dictString(dict["fileRef"])
return episode
}
}

/// 片库里的一部剧：元数据（可空，匹配不上也有条目，
/// 用文件夹名兜底）+ 全部已绑定的集
struct ScrapedShow: Identifiable, Equatable {
var id: String = UUID().uuidString
var sourceId: String = ""
var folderRef: String = ""
var folderName: String = ""
/// 解析出的检索名（改绑时的默认搜索词）
var queryTitle: String = ""
var title: String = ""
var originalTitle: String = ""
var overview: String = ""
var coverURL: String = ""
var year: String = ""
/// tmdb / bangumi / ""（未匹配）
var metaSource: String = ""
var externalId: String = ""
/// tv / movie
var mediaKind: String = "tv"
var episodes: [ScrapedEpisode] = []
var updatedAt: Date = Date()

var seasons: [Int] {
Array(Set(episodes.map(\.season))).sorted()
}

func episodes(inSeason season: Int) -> [ScrapedEpisode] {
episodes
.filter { $0.season == season}
.sorted {
($0.number, $0.fileName) < ($1.number, $1.fileName)
}
}

func toJSON() -> [String: Any] {
[
"id": id, "sourceId": sourceId, "folderRef": folderRef,
"folderName": folderName, "queryTitle": queryTitle,
"title": title, "originalTitle": originalTitle,
"overview": overview, "coverURL": coverURL, "year": year,
"metaSource": metaSource, "externalId": externalId,
"mediaKind": mediaKind,
"episodes": episodes.map { $0.toJSON()},
"updatedAt": AppData.isoString(updatedAt),
]
}

static func fromJSON(_ dict: [String: Any]) -> ScrapedShow? {
var show = ScrapedShow()
show.id = JSON.dictString(dict["id"])
show.sourceId = JSON.dictString(dict["sourceId"])
guard !show.id.isEmpty, !show.sourceId.isEmpty else { return nil}
show.folderRef = JSON.dictString(dict["folderRef"])
show.folderName = JSON.dictString(dict["folderName"])
show.queryTitle = JSON.dictString(dict["queryTitle"])
show.title = JSON.dictString(dict["title"])
show.originalTitle = JSON.dictString(dict["originalTitle"])
show.overview = JSON.dictString(dict["overview"])
show.coverURL = JSON.dictString(dict["coverURL"])
show.year = JSON.dictString(dict["year"])
show.metaSource = JSON.dictString(dict["metaSource"])
show.externalId = JSON.dictString(dict["externalId"])
show.mediaKind = JSON.dictString(dict["mediaKind"]).isEmpty
? "tv": JSON.dictString(dict["mediaKind"])
show.episodes = (dict["episodes"] as? [Any] ?? [])
.compactMap { ($0 as? [String: Any]).map(ScrapedEpisode.fromJSON)}
show.updatedAt = AppData.parseISODate(dict["updatedAt"]) ?? Date(timeIntervalSince1970: 0)
return show
}
}

/// 片库存储：落盘 library.json（数据目录），按
/// sourceId 分组；同一源同一文件夹重刮即整部替换
@MainActor
final class LibraryStore: ObservableObject {
@Published private(set) var shows: [ScrapedShow] = []

private let file: URL
/// 持续刮削名单落盘（修复轮 29）：刮过的文件夹
private let watchedFile: URL

init(dataDirectory: URL) {
file = dataDirectory.appendingPathComponent("library.json")
watchedFile = dataDirectory.appendingPathComponent("scrape-watched.json")
if let rows = AppData.readJSON(file) as? [Any] {
shows = rows
.compactMap { ($0 as? [String: Any]).flatMap(ScrapedShow.fromJSON)}
.sorted { $0.title < $1.title}
}
if let rows = AppData.readJSON(watchedFile) as? [Any] {
watchedFolders = rows.compactMap { $0 as? [String: String] }
}
}

func shows(forSource sourceId: String) -> [ScrapedShow] {
shows.filter { $0.sourceId == sourceId}
}

/// 刮削结果入库：同一部剧的旧条目整部替换（重刮
/// = 刷新），手动改绑过的按 id 走 update。「同一
/// 部剧」按同源 + 同文件夹 + 同检索名（归一化）认
/// （优化轮 ⑬）——旧版按同夹一刀切，同夹的其他剧
/// 会被连带删掉，一夹多剧永远只剩最后刮的一部
/// 归一化检索名缓存（批次 C）：upsert 每部都要对全库
/// 逐部 normalize，刮一夹多部即 O(n²) 次字符串清洗且
/// 在主线程；按 id 缓存、queryTitle 变了自动失效
private var normalizedQueryCache: [String: (query: String, normalized: String)] = [:]

private func normalizedQueryTitle(of show: ScrapedShow) -> String {
if let cached = normalizedQueryCache[show.id],
   cached.query == show.queryTitle {
return cached.normalized
}
let normalized = ScrapeNameParser.normalize(show.queryTitle)
normalizedQueryCache[show.id] = (show.queryTitle, normalized)
return normalized
}

/// persist 为假时只更新内存并发布（海报墙照常逐部刷
/// 新），落盘由调用方批量收口（flushSave）——刮削一
/// 夹多部时原先每部都全库序列化落盘（批次 C）
func upsert(_ show: ScrapedShow, persist: Bool = true) {
let identity = ScrapeNameParser.normalize(show.queryTitle)
var next = shows.filter {
if $0.id == show.id { return false }
let sameWork = $0.sourceId == show.sourceId
&& $0.folderRef == show.folderRef
&& !identity.isEmpty
&& normalizedQueryTitle(of: $0) == identity
return !sameWork
}
next.append(show)
shows = next.sorted { $0.title < $1.title}
if persist { save() }
}

func removeShow(id: String, persist: Bool = true) {
shows.removeAll { $0.id == id}
normalizedQueryCache.removeValue(forKey: id)
if persist { save() }
}

/// 批量入库收口：把 persist:false 的改动一次落盘
func flushSave() {
save()
}

private func save() {
AppData.writeJSON(shows.map { $0.toJSON()}, to: file)
}

// MARK: - 后台刮削队列与持续刮削（修复轮 29）

struct ScrapeJob: Identifiable {
let id = UUID()
var source: FileSource
var folderRef: String?
var folderName: String
var tmdbKeys: [String]
/// 手动重刮（优化轮 ⑭）：为真时已匹配条目也重新
/// 匹配，不走锁定沿用；自动/持续刮削恒为假
var force: Bool = false
var phase: String = "排队中"
}

/// 正在刮的任务（片库头部进度行读它）
@Published private(set) var activeScrapeJob: ScrapeJob?
/// 还在排队的任务数
@Published private(set) var queuedScrapeCount = 0
/// 最近一次刮削的结果一句话（片库头部展示）
@Published var lastScrapeNote: String?

private var scrapeQueue: [ScrapeJob] = []
private var scrapeWorker: Task<Void, Never>?
/// 刮削代次（批次 C 取消功能）：取消时递增，旧 worker
/// 收尾时凭代次不符不再回写状态、不误伤取消后新入队
/// 的任务
private var scrapeGeneration = 0

/// 取消全部刮削（批次 C 补齐）：清排队、取消正在刮
/// 的（引擎在文件夹列举/分组/匹配各检查点停下，已入
/// 库的保留并落盘）；无任务时无操作。持续名单不动，
/// 下次打开仍会回查
func cancelAllScrapes() {
guard scrapeWorker != nil || !scrapeQueue.isEmpty else { return }
scrapeGeneration += 1
scrapeQueue = []
queuedScrapeCount = 0
activeScrapeJob = nil
scrapeWorker?.cancel()
scrapeWorker = nil
lastScrapeNote = "刮削已取消"
DiaryStore.shared.add("刮削取消：用户取消全部刮削任务")
}
@Published private(set) var watchedFolders: [[String: String]] = []
private var continuousChecked = false

private static func scrapeKey(
sourceId: String, folderRef: String?
) -> String {
sourceId + "|" + (folderRef ?? "")
}

/// 点即开刮（修复轮 29，用户定「只要点了就刮削、
/// 后台持续」）：入队后台串行执行、点按立刻返回；
/// 同一夹已在刮或已排队则不重复入队。刮过的文件
/// 夹记入持续名单，之后每次打开 App 自动回查新
/// 文件（见 kickContinuousScrape）
@discardableResult
func enqueueScrape(
source: FileSource, folderRef: String?,
folderName: String, tmdbKeys: [String],
force: Bool = false
) -> Bool {
let key = Self.scrapeKey(
sourceId: source.id, folderRef: folderRef
)
if let active = activeScrapeJob,
   Self.scrapeKey(
    sourceId: active.source.id, folderRef: active.folderRef
   ) == key {
// 入队留痕（修复轮 32）：刮削全链静默是「刮削也
// 没有」无从定位的根源——入队/跳过/完成都记日记
DiaryStore.shared.add(
"刮削跳过：「\(folderName)」已在刮或已排队"
)
return false
}
if scrapeQueue.contains(where: {
Self.scrapeKey(
    sourceId: $0.source.id, folderRef: $0.folderRef
) == key
}) {
DiaryStore.shared.add(
"刮削跳过：「\(folderName)」已在刮或已排队"
)
return false
}
DiaryStore.shared.add(
"刮削入队：「\(folderName)」(源「\(source.name)」)"
)
rememberWatched(
sourceId: source.id, folderRef: folderRef ?? "",
folderName: folderName
)
scrapeQueue.append(ScrapeJob(
source: source, folderRef: folderRef,
folderName: folderName, tmdbKeys: tmdbKeys,
force: force
))
queuedScrapeCount = scrapeQueue.count
startScrapeWorkerIfNeeded()
return true
}

private func startScrapeWorkerIfNeeded() {
guard scrapeWorker == nil else { return }
let generation = scrapeGeneration
scrapeWorker = Task { [weak self] in
guard let self else { return }
while generation == self.scrapeGeneration,
      !self.scrapeQueue.isEmpty {
let job = self.scrapeQueue.removeFirst()
self.queuedScrapeCount = self.scrapeQueue.count
self.activeScrapeJob = job
let jobId = job.id
let outcome = await ScrapeEngine.run(
source: job.source, folderRef: job.folderRef,
folderName: job.folderName, tmdbKeys: job.tmdbKeys,
force: job.force, library: self
) { [weak self] phase in
self?.updateScrapePhase(jobId: jobId, phase: phase)
}
guard generation == self.scrapeGeneration else { return }
DiaryStore.shared.add(
"刮削完成：「\(job.folderName)」"
+ "\(outcome.showCount) 部剧 / "
+ "\(outcome.fileCount) 个文件，匹配 "
+ "\(outcome.matchedCount) 部"
+ (outcome.notes.isEmpty
    ? "" : "；注：\(outcome.notes.joined(separator: "；"))")
)
if outcome.fileCount == 0,
   let first = outcome.notes.first {
self.lastScrapeNote = "「\(job.folderName)」\(first)"
} else {
self.lastScrapeNote =
"「\(job.folderName)」刮削完成："
+ "\(outcome.showCount) 部剧 / "
+ "\(outcome.fileCount) 个文件，匹配 "
+ "\(outcome.matchedCount) 部"
}
self.activeScrapeJob = nil
}
if generation == self.scrapeGeneration {
self.scrapeWorker = nil
}
}
}

private func updateScrapePhase(jobId: UUID, phase: String) {
if activeScrapeJob?.id == jobId {
activeScrapeJob?.phase = phase
}
}

private func rememberWatched(
sourceId: String, folderRef: String, folderName: String
) {
let exists = watchedFolders.contains {
$0["sourceId"] == sourceId && $0["folderRef"] == folderRef
}
if !exists {
watchedFolders.append([
"sourceId": sourceId, "folderRef": folderRef,
"folderName": folderName,
])
AppData.writeJSON(watchedFolders, to: watchedFile)
}
}

/// 当前源的可刮削文件夹（2.3.4）：设置页列表读它
func watchedFolders(forSource sourceId: String) -> [[String: String]] {
watchedFolders.filter { $0["sourceId"] == sourceId }
}

/// 从持续刮削名单移除（2.3.4）：只停后续回查，
/// 已入库的剧目不动、不删数据
func removeWatched(sourceId: String, folderRef: String) {
let removedName = watchedFolders.first {
$0["sourceId"] == sourceId && $0["folderRef"] == folderRef
}.flatMap { $0["folderName"] }
watchedFolders.removeAll {
$0["sourceId"] == sourceId && $0["folderRef"] == folderRef
}
AppData.writeJSON(watchedFolders, to: watchedFile)
if let removedName {
DiaryStore.shared.add(
"刮削名单移除：「\(removedName)」不再自动回查"
)
}
}

/// 持续回查（修复轮 29）：每次进程生命周期只查一
/// 轮——逐个回查刮过的文件夹，发现库里没有的新
/// 文件就自动入队重刮（整夹重刮、入库整部替换，
/// 幂等）；源离线/读取失败静默跳过，不打扰用户。
/// iOS 杀进程后无法常驻，靠下次打开自动接上
func kickContinuousScrape(
sources: [FileSource], tmdbKeys: [String]
) {
guard !continuousChecked else { return }
continuousChecked = true
let watched = watchedFolders
// 回查留痕（修复轮 32）：名单是空的就明说——用户
// 以为「打开就自动刮」，其实从没刮过的文件夹不在
// 名单里，这行就是判读依据
DiaryStore.shared.add(
"持续刮削回查：已刮过的文件夹 \(watched.count) 个"
)
guard !watched.isEmpty else { return }
Task {
for entry in watched {
if Task.isCancelled { return }
guard let sourceId = entry["sourceId"],
      let folderRef = entry["folderRef"],
      let folderName = entry["folderName"],
      let source = sources.first(where: {
        $0.id == sourceId
      })
else { continue }
let client = createFileSourceClient(source)
guard let files = try? await ScrapeEngine.collectFiles(
client: client,
rootPath: folderRef.isEmpty ? nil : folderRef,
rootName: folderName
) else { continue }
let knownRefs = Set(
shows.filter {
$0.sourceId == sourceId && $0.folderRef == folderRef
}.flatMap { $0.episodes.map(\.fileRef) }
)
if files.contains(where: {
!knownRefs.contains($0.entry.href)
}) {
enqueueScrape(
source: source,
folderRef: folderRef.isEmpty ? nil : folderRef,
folderName: folderName, tmdbKeys: tmdbKeys
)
}
}
}
}
}

// MARK: - 文件名解析

/// 文件名清洗与解析：去掉发布组/分辨率/编码等噪声，
/// 抽出剧名、季号、集号。认不出的集号给 0，引擎按
/// 文件名序补号；剧名抽空时用所在文件夹名兜底
enum ScrapeNameParser {
struct Parsed {
var title: String = ""
var season: Int = 1
var episode: Int = 0
}

private static let noiseTokens: Set<String> = [
"2160p", "1080p", "720p", "480p", "4k", "8k", "uhd", "fhd", "hd",
"x264", "x265", "h264", "h265", "hevc", "avc", "av1",
"aac", "ac3", "dts", "flac", "mp3", "opus",
"bluray", "blu-ray", "bdrip", "web-dl", "webdl", "webrip",
"hdtv", "dvdrip", "remux", "10bit", "8bit", "hdr", "sdr",
"chs", "cht", "简繁", "简体", "繁体", "中字", "双语", "国配",
"完结", "全集", "合集", "更新", "发布", "压制", "字幕组",
]

static func parse(fileName: String, folderName: String) -> Parsed {
var parsed = Parsed()
var work = (fileName as NSString).deletingPathExtension

// 季集联合式 S01E02（大小写不计）
if let match = firstMatch(
#"(?i)S(\d{1,2})\s*E(\d{1,3})"#, in: work
) {
parsed.season = Int(match[1]) ?? 1
parsed.episode = Int(match[2]) ?? 0
work = remove(work, match)
}
// 第 X 季
if parsed.season == 1,
let match = firstMatch(#"第\s*(\d{1,2})\s*季"#, in: work) {
parsed.season = Int(match[1]) ?? 1
work = remove(work, match)
}
if parsed.season == 1,
let match = firstMatch(#"(?i)Season\s*(\d{1,2})"#, in: work) {
parsed.season = Int(match[1]) ?? 1
work = remove(work, match)
}
// 集号：第 X 集/话、EPxx、[xx]、- xx、结尾数字
if parsed.episode == 0,
let match = firstMatch(#"第\s*(\d{1,3})\s*[集话話]"#, in: work) {
parsed.episode = Int(match[1]) ?? 0
work = remove(work, match)
}
if parsed.episode == 0,
let match = firstMatch(#"(?i)\bEP\s*(\d{1,3})\b"#, in: work) {
parsed.episode = Int(match[1]) ?? 0
work = remove(work, match)
}
if parsed.episode == 0,
let match = firstMatch(#"\[\s*(\d{1,3})(?:v\d)?\s*\]"#, in: work) {
parsed.episode = Int(match[1]) ?? 0
work = remove(work, match)
}
if parsed.episode == 0,
let match = firstMatch(#"\s-\s(\d{1,3})(?=\s|$)"#, in: work) {
parsed.episode = Int(match[1]) ?? 0
work = remove(work, match)
}
parsed.title = cleanTitle(work)
if parsed.episode == 0 {
// 结尾独立数字兜底（如「剧名 12」「剧名_12」）
if let match = firstMatch(#"[\s._](\d{1,3})$"#, in: parsed.title) {
parsed.episode = Int(match[1]) ?? 0
parsed.title = remove(parsed.title, match)
.trimmingCharacters(in:.whitespaces)
}
}
if parsed.title.isEmpty {
parsed.title = cleanTitle(folderName)
}
return parsed
}

/// 文件夹名是否为纯数字/季集标记形态（优化轮 ⑫）：
/// 这类名字（如「45」「第2季」「Season 2」「S02」）
/// 不是剧名、只携带季/集号信息。返回的 season /
/// episode 为 0 表示该项无信息；四位年份数只认
/// 形态、不当集号
static func numericFolderInfo(
_ rawName: String
) -> (isNumeric: Bool, season: Int, episode: Int) {
let raw = rawName.trimmingCharacters(in:.whitespaces)
if let match = firstMatch(#"^(\d{1,4})$"#, in: raw) {
let number = Int(match[1]) ?? 0
if (1900...2099).contains(number) {
return (true, 0, 0)
}
return (true, 0, number)
}
let cleaned = cleanTitle(rawName)
if let match = firstMatch(#"^第\s*(\d{1,2})\s*季$"#, in: cleaned) {
return (true, Int(match[1]) ?? 0, 0)
}
if let match = firstMatch(#"^第\s*(\d{1,3})\s*[集话話]$"#, in: cleaned) {
return (true, 0, Int(match[1]) ?? 0)
}
if let match = firstMatch(#"(?i)^Season\s*(\d{1,2})$"#, in: cleaned) {
return (true, Int(match[1]) ?? 0, 0)
}
if let match = firstMatch(#"(?i)^S(\d{1,2})$"#, in: cleaned) {
return (true, Int(match[1]) ?? 0, 0)
}
return (false, 0, 0)
}

/// 带文件夹链的解析（优化轮 ⑫⑬）：folderChain 是
/// 从刮削根到文件所在文件夹的文件夹名序列（末位
/// 是所在文件夹）。纯数字/季集标记文件夹不当剧
/// 名：数字转季/集号，剧名向上继承最近的非数字
/// 祖先文件夹；文件名本身解析出的标题若只是数
/// 字（如「45.mp4」），同样不当剧名、数字转集号
static func parse(
fileName: String, folderChain: [String]
) -> Parsed {
var parsed = parse(
fileName: fileName, folderName: folderChain.last ?? ""
)
// 标题（文件名或所在文件夹名兜底给出的）若只是
// 数字/季集标记，不是剧名：清空待继承，数字在
// 集号空缺时转作集号
if !parsed.title.isEmpty {
let info = numericFolderInfo(parsed.title)
if info.isNumeric {
if parsed.episode == 0 {
parsed.episode = info.episode
}
parsed.title = ""
}
}
// 文件名里有没有显式季标记（有则文件夹的季号
// 不覆盖，与单夹解析同口径）
let stem = (fileName as NSString).deletingPathExtension
let fileHasSeason = firstMatch(
#"(?i)S\d{1,2}\s*E\d{1,3}"#, in: stem
) != nil || firstMatch(
#"第\s*\d{1,2}\s*季"#, in: stem
) != nil || firstMatch(
#"(?i)Season\s*\d{1,2}"#, in: stem
) != nil
// 从内向外走文件夹链：数字/季集标记夹贡献季集
// 号（内层优先、先到先得），第一个能清洗出非
// 空标题的普通文件夹就是继承剧名
var inheritedTitle = ""
var folderSeason = 0
var folderEpisode = 0
for name in folderChain.reversed() {
let info = numericFolderInfo(name)
if info.isNumeric {
if folderSeason == 0 { folderSeason = info.season }
if folderEpisode == 0 { folderEpisode = info.episode }
continue
}
let cleaned = cleanTitle(name)
if cleaned.isEmpty { continue }
inheritedTitle = cleaned
break
}
if !fileHasSeason, parsed.season == 1, folderSeason > 0 {
parsed.season = folderSeason
}
if parsed.episode == 0, folderEpisode > 0 {
parsed.episode = folderEpisode
}
if parsed.title.isEmpty {
parsed.title = inheritedTitle
}
return parsed
}

/// 标题清洗：去括号段、噪声词、分隔符与年份尾巴
static func cleanTitle(_ raw: String) -> String {
var text = raw
// 括号段整段去掉（发布组、年份、备注多在里面）
for pattern in [#"\[[^\]]*\]"#, #"\([^)]*\)"#,
#"]*】"#, #"（[^）]*）"#] {
text = replaceAll(pattern, in: text, with: " ")
}
text = text.replacingOccurrences(of: ".", with: " ")
text = text.replacingOccurrences(of: "_", with: " ")
var words = text
.components(separatedBy:.whitespaces)
.filter { !$0.isEmpty }
words = words.filter { word in
!noiseTokens.contains(word.lowercased())
}
// 结尾年份（如 2019）去掉，不当剧名一部分
if let last = words.last,
last.count == 4, Int(last) != nil,
(1900...2099).contains(Int(last) ?? 0) {
words.removeLast()
}
return words.joined(separator: " ")
.trimmingCharacters(in:.whitespaces)
}

/// 归一化比较键：小写 + 去空格/标点，供分组与
/// 匹配时的标题相等判定
static func normalize(_ text: String) -> String {
text.lowercased().components(separatedBy:.alphanumerics.inverted)
.joined()
}

// MARK: 正则小工具（返回捕获组 + 整段范围）

private struct Match {
var groups: [String]
var range: Range<String.Index>

subscript(index: Int) -> String {
groups.indices.contains(index) ? groups[index] : ""
}
}

/// 正则缓存（批次 C）：解析每个文件要跑十余个模式，
/// 原先每次现编译 NSRegularExpression，3000 文件即
/// 数万次编译且在主线程；模式集固定，缓存复用。
/// NSRegularExpression 本身线程安全，字典读写加锁
private static let regexLock = NSLock()
private static var regexCache: [String: NSRegularExpression] = [:]

private static func cachedRegex(_ pattern: String) -> NSRegularExpression? {
regexLock.lock()
defer { regexLock.unlock() }
if let cached = regexCache[pattern] { return cached }
guard let regex = try? NSRegularExpression(pattern: pattern)
else { return nil }
regexCache[pattern] = regex
return regex
}

private static func firstMatch(
_ pattern: String, in text: String
) -> Match? {
guard let regex = cachedRegex(pattern),
let result = regex.firstMatch(
in: text, range: NSRange(text.startIndex..., in: text)
),
let range = Range(result.range, in: text)
else { return nil}
var groups: [String] = []
for index in 0..<result.numberOfRanges {
if let groupRange = Range(result.range(at: index), in: text) {
groups.append(String(text[groupRange]))
} else {
groups.append("")
}
}
return Match(groups: groups, range: range)
}

private static func remove(_ text: String, _ match: Match) -> String {
var text = text
text.replaceSubrange(match.range, with: " ")
return text
}

private static func replaceAll(
_ pattern: String, in text: String, with replacement: String
) -> String {
guard let regex = cachedRegex(pattern)
else { return text}
return regex.stringByReplacingMatches(
in: text,
range: NSRange(text.startIndex..., in: text),
withTemplate: replacement
)
}
}

// MARK: - 元数据候选与双源服务

/// 一条元数据候选（搜索结果/改绑列表共用）
struct MetaCandidate: Identifiable {
    var source: String = ""       // tmdb / bangumi / douban / maoyan / bilibili
    var externalId: String = ""
    var kind: String = "tv"       // tv / movie
    var title: String = ""
    var originalTitle: String = ""
    var overview: String = ""
    var coverURL: String = ""
    var year: String = ""

    var id: String { "\(source):\(externalId)" }
}

/// 刮削用的极简 HTTP：JSON 进出，20 秒超时；
/// Bangumi 要求带 UA，用现成的浏览器 UA 常量
enum ScrapeHTTP {
    /// 刮削专用会话（批次 C）：原先走 URLSession.shared，
    /// 无连接数上限、缓存策略默认；五源并发 + 换词重试
    /// 时对同一元数据站可堆很多连接。限每主机 4 连接、
    /// 不用本地缓存（元数据要新不要旧），超时仍 20 秒
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    static func getJSON(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: request)
        return (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any] ?? [:]
    }

    /// 顶层是数组的 JSON（豆瓣搜索）：可选 Referer
    /// （豆瓣无 Referer 时常返空/403）
    static func getJSONArray(
        _ url: URL, referer: String? = nil
    ) async throws -> [Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        let (data, _) = try await session.data(for: request)
        return (try? JSONSerialization.jsonObject(with: data))
            as? [Any] ?? []
    }

    static func postJSON(
        _ url: URL, body: [String: Any]
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await session.data(for: request)
        return (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any] ?? [:]
    }
}

/// 多源元数据服务（用户定案：TMDB 主 + 国内豆瓣/
/// 猫眼补真人剧电影 + Bangumi/Bilibili 补动漫 +
/// 手动纠错）。每源独立失败互不拖累；TMDB 无 Key
/// 或请求失败时上层自动只用其余各源结果
enum MetadataService {
    /// 多源搜索：TMDB 在前（有 Key 才查），其后
    /// Bangumi、豆瓣、猫眼、Bilibili；改绑列表与
    /// 自动匹配共用
    static func searchAll(
        title: String, tmdbKeys: [String]
    ) async -> (candidates: [MetaCandidate], tmdbFailed: Bool) {
        // 已取消就不再发五源请求（批次 C）：刮削任务被
        // 取消/超时后换词重试不该继续烧网络
        if Task.isCancelled { return ([], false) }
        // 五源并发（修复轮 34 刮削优化）：原先逐源串行，
        // 一部剧最坏要等五轮网络往返；并发查、合并顺序
        // 不变（TMDB → Bangumi → 豆瓣 → 猫眼 →
        // Bilibili），挑条逻辑不受影响
        func tmdbPart() async -> (list: [MetaCandidate], failed: Bool) {
            // 多 Key 槽（2.3.2）：按顺序逐个试 Key，只
            // 有请求报错才换下一个；请求成功（哪怕 0 命
            // 中）即有效，不烧下一个 Key；全部 Key 都
            // 失败才算失败；列表为空时与原来一致（不查、
            // 不算失败）
            let keys = tmdbKeys.filter { !$0.isEmpty }
            for key in keys {
                do {
                    let list = try await tmdbSearch(title: title, key: key)
                    return (list, false)
                } catch {
                    continue
                }
            }
            return ([], !keys.isEmpty)
        }
        async let tmdbResult = tmdbPart()
        async let bangumiResult = (try? await bangumiSearch(title: title)) ?? []
        async let doubanResult = (try? await doubanSearch(title: title)) ?? []
        async let maoyanResult = (try? await maoyanSearch(title: title)) ?? []
        async let bilibiliResult = (try? await bilibiliSearch(title: title)) ?? []
        let tmdb = await tmdbResult
        var candidates: [MetaCandidate] = []
        candidates += tmdb.list
        candidates += await bangumiResult
        candidates += await doubanResult
        candidates += await maoyanResult
        candidates += await bilibiliResult
        return (candidates, tmdb.failed)
    }

    /// 自动匹配挑条：标题归一化相等优先，其次按源
    /// 偏好 TMDB → 豆瓣 → 猫眼 → Bangumi →
    /// Bilibili 取各源第一条，最后任意第一条
    static func pick(
        from candidates: [MetaCandidate], queryTitle: String
    ) -> MetaCandidate? {
        let key = ScrapeNameParser.normalize(queryTitle)
        if !key.isEmpty {
            if let exact = candidates.first(where: {
                ScrapeNameParser.normalize($0.title) == key
                    || ScrapeNameParser.normalize($0.originalTitle) == key
            }) {
                return exact
            }
        }
        if let tmdb = candidates.first(where: { $0.source == "tmdb" }) {
            return tmdb
        }
        for source in ["douban", "maoyan", "bangumi", "bilibili"] {
            if let hit = candidates.first(where: { $0.source == source }) {
                return hit
            }
        }
        return candidates.first
    }

    /// 拉某候选的集标题表：[季: [集: 标题]]
    static func episodeTitles(
        candidate: MetaCandidate, seasons: [Int], tmdbKeys: [String]
    ) async -> [Int: [Int: String]] {
        if candidate.source == "tmdb" {
            guard candidate.kind == "tv" else { return [:] }
            var result: [Int: [Int: String]] = [:]
            for season in seasons {
                if Task.isCancelled { return result }
                // 多 Key 槽（2.3.2）：按顺序逐个试 Key，
                // 请求成功即用（哪怕 0 集），只有报错
                // 才换下一个；全失败则跳过该季
                var json: [String: Any]?
                for key in tmdbKeys where !key.isEmpty {
                    guard let url = URL(string:
                        "https://api.themoviedb.org/3/tv/\(candidate.externalId)"
                        + "/season/\(season)?api_key=\(key)&language=zh-CN"
                    ) else { continue }
                    if let fetched = try? await ScrapeHTTP.getJSON(url),
                       (fetched["success"] as? Bool) != false {
                        json = fetched
                        break
                    }
                }
                guard let json else { continue }
                var titles: [Int: String] = [:]
                for row in (json["episodes"] as? [Any] ?? []) {
                    guard let dict = row as? [String: Any] else { continue }
                    let number = JSON.dictInt(dict["episode_number"])
                    let name = JSON.dictString(dict["name"])
                    if number > 0, !name.isEmpty { titles[number] = name }
                }
                if !titles.isEmpty { result[season] = titles }
            }
            return result
        }
        if candidate.source == "bangumi" {
            // Bangumi 条目按单部计，集标题只对第 1 季
            var titles: [Int: String] = [:]
            var offset = 0
            while offset < 1000 {
                if Task.isCancelled { break }
                guard let url = URL(string:
                    "https://api.bgm.tv/v0/episodes?subject_id="
                    + "\(candidate.externalId)&type=0&limit=100&offset=\(offset)"
                ) else { break }
                guard let json = try? await ScrapeHTTP.getJSON(url)
                else { break }
                let rows = (json["data"] as? [Any] ?? [])
                    .compactMap { $0 as? [String: Any] }
                if rows.isEmpty { break }
                for row in rows {
                    let number = JSON.dictInt(row["ep"])
                    let cn = JSON.dictString(row["name_cn"])
                    let name = JSON.dictString(row["name"])
                    let title = cn.isEmpty ? name : cn
                    if number > 0, !title.isEmpty { titles[number] = title }
                }
                if rows.count < 100 { break }
                offset += 100
            }
            return titles.isEmpty ? [:] : [1: titles]
        }
        // 豆瓣/猫眼/Bilibili 无免 Key 的集标题接口，不取（返回空表）
        return [:]
    }

    // MARK: TMDB

    private static func tmdbSearch(
        title: String, key: String
    ) async throws -> [MetaCandidate] {
        let query = title.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed
        ) ?? title
        guard let url = URL(string:
            "https://api.themoviedb.org/3/search/multi?api_key=\(key)"
            + "&language=zh-CN&query=\(query)"
        ) else { return [] }
        let json = try await ScrapeHTTP.getJSON(url)
        // TMDB 报错体（2.3.2）：无效 Key 等返回 401 +
        // {"success": false, ...}，getJSON 本身不抛错
        // （URLSession 不因 HTTP 状态抛错），这里显式
        // 判错抛出去，调用点才能换下一个 Key；空结果
        // 没有 success 字段，不受影响
        if (json["success"] as? Bool) == false {
            throw URLError(.badServerResponse)
        }
        var candidates: [MetaCandidate] = []
        for row in (json["results"] as? [Any] ?? []) {
            guard let dict = row as? [String: Any] else { continue }
            let mediaType = JSON.dictString(dict["media_type"])
            guard mediaType == "tv" || mediaType == "movie" else { continue }
            var candidate = MetaCandidate()
            candidate.source = "tmdb"
            candidate.externalId = "\(JSON.dictInt(dict["id"]))"
            candidate.kind = mediaType
            candidate.title = JSON.dictString(
                dict[mediaType == "tv" ? "name" : "title"]
            )
            candidate.originalTitle = JSON.dictString(
                dict[mediaType == "tv" ? "original_name" : "original_title"]
            )
            candidate.overview = JSON.dictString(dict["overview"])
            let poster = JSON.dictString(dict["poster_path"])
            candidate.coverURL = poster.isEmpty
                ? "" : "https://image.tmdb.org/t/p/w500\(poster)"
            let dateText = JSON.dictString(
                dict[mediaType == "tv" ? "first_air_date" : "release_date"]
            )
            candidate.year = String(dateText.prefix(4))
            if !candidate.title.isEmpty {
                candidates.append(candidate)
            }
            if candidates.count >= 8 { break }
        }
        return candidates
    }

    // MARK: Bangumi

    private static func bangumiSearch(
        title: String
    ) async throws -> [MetaCandidate] {
        guard let url = URL(string: "https://api.bgm.tv/v0/search/subjects")
        else { return [] }
        let json = try await ScrapeHTTP.postJSON(url, body: [
            "keyword": title,
            "sort": "match",
            "filter": ["type": [2, 6]],
        ])
        var candidates: [MetaCandidate] = []
        for row in (json["data"] as? [Any] ?? []) {
            guard let dict = row as? [String: Any] else { continue }
            var candidate = MetaCandidate()
            candidate.source = "bangumi"
            candidate.externalId = "\(JSON.dictInt(dict["id"]))"
            candidate.kind = "tv"
            let cn = JSON.dictString(dict["name_cn"])
            candidate.title = cn.isEmpty
                ? JSON.dictString(dict["name"]) : cn
            candidate.originalTitle = JSON.dictString(dict["name"])
            candidate.overview = JSON.dictString(dict["summary"])
            if let images = dict["images"] as? [String: Any] {
                candidate.coverURL = JSON.dictString(images["large"])
            }
            candidate.year = String(JSON.dictString(dict["date"]).prefix(4))
            if !candidate.title.isEmpty {
                candidates.append(candidate)
            }
            if candidates.count >= 8 { break }
        }
        return candidates
    }

    // MARK: 豆瓣

    /// 豆瓣公开搜索（免 Key）：中文条目与海报最全的
    /// 国内源；接口无 Referer 时常返空，故带 Referer
    private static func doubanSearch(
        title: String
    ) async throws -> [MetaCandidate] {
        let query = title.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed
        ) ?? title
        guard let url = URL(string:
            "https://movie.douban.com/j/search_subjects?type=all"
            + "&sort=recommend&page_limit=20&query=\(query)"
        ) else { return [] }
        let rows = try await ScrapeHTTP.getJSONArray(
            url, referer: "https://movie.douban.com/"
        )
        var candidates: [MetaCandidate] = []
        for row in rows {
            guard let dict = row as? [String: Any] else { continue }
            var candidate = MetaCandidate()
            candidate.source = "douban"
            candidate.externalId = JSON.dictString(dict["id"])
            candidate.kind = "tv"
            candidate.title = JSON.dictString(dict["title"])
            let subTitle = JSON.dictString(dict["sub_title"])
            candidate.originalTitle = subTitle == candidate.title
                ? "" : subTitle
            candidate.coverURL = JSON.dictString(dict["cover"])
            candidate.year = JSON.dictString(dict["year"])
            if !candidate.title.isEmpty {
                candidates.append(candidate)
            }
            if candidates.count >= 8 { break }
        }
        return candidates
    }

    // MARK: 猫眼

    /// 猫眼搜索（免 Key）：国内影视库，电影/剧集分
    /// 区返回；海报地址里的 w.h 是尺寸占位，替换为
    /// 固定尺寸才可直出
    private static func maoyanSearch(
        title: String
    ) async throws -> [MetaCandidate] {
        let query = title.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed
        ) ?? title
        guard let url = URL(string:
            "https://i.maoyan.com/ajax/search?kw=\(query)&cityId=1"
        ) else { return [] }
        let json = try await ScrapeHTTP.getJSON(url)
        var candidates: [MetaCandidate] = []
        for (section, kind) in [("movies", "movie"), ("tv", "tv")] {
            let list = (json[section] as? [String: Any])?["list"]
                as? [Any] ?? []
            for row in list {
                guard let dict = row as? [String: Any] else { continue }
                var candidate = MetaCandidate()
                candidate.source = "maoyan"
                candidate.externalId = "\(JSON.dictInt(dict["id"]))"
                candidate.kind = kind
                candidate.title = JSON.dictString(dict["nm"])
                candidate.originalTitle = JSON.dictString(dict["enm"])
                candidate.coverURL = JSON.dictString(dict["img"])
                    .replacingOccurrences(of: "/w.h/", with: "/128.180/")
                candidate.year = String(
                    JSON.dictString(dict["rt"]).prefix(4)
                )
                if !candidate.title.isEmpty {
                    candidates.append(candidate)
                }
                if candidates.count >= 8 { break }
            }
            if candidates.count >= 8 { break }
        }
        return candidates
    }

    // MARK: Bilibili

    /// Bilibili 番剧搜索（免 Key）：补国内动漫条目；
    /// 标题带 <em> 高亮标签，入库前剥掉
    private static func bilibiliSearch(
        title: String
    ) async throws -> [MetaCandidate] {
        let query = title.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed
        ) ?? title
        guard let url = URL(string:
            "https://api.bilibili.com/x/web-interface/search/type"
            + "?search_type=media_bangumi&keyword=\(query)&page=1"
        ) else { return [] }
        let json = try await ScrapeHTTP.getJSON(url)
        let rows = (json["data"] as? [String: Any])?["result"]
            as? [Any] ?? []
        let yearFormatter = DateFormatter()
        yearFormatter.dateFormat = "yyyy"
        var candidates: [MetaCandidate] = []
        for row in rows {
            guard let dict = row as? [String: Any] else { continue }
            var candidate = MetaCandidate()
            candidate.source = "bilibili"
            candidate.externalId = "\(JSON.dictInt(dict["season_id"]))"
            candidate.kind = "tv"
            candidate.title = stripTags(JSON.dictString(dict["title"]))
            candidate.overview = JSON.dictString(dict["desc"])
            var cover = JSON.dictString(dict["cover"])
            if cover.hasPrefix("//") { cover = "https:" + cover }
            candidate.coverURL = cover
            let pubdate = JSON.dictInt64(dict["pubdate"])
            if pubdate > 0 {
                candidate.year = yearFormatter.string(
                    from: Date(timeIntervalSince1970: TimeInterval(pubdate))
                )
            }
            if !candidate.title.isEmpty {
                candidates.append(candidate)
            }
            if candidates.count >= 8 { break }
        }
        return candidates
    }

    /// 剥 HTML 标签（Bilibili 搜索标题的高亮 <em> 等）
    private static func stripTags(_ text: String) -> String {
        var result = ""
        var inTag = false
        for character in text {
            if character == "<" {
                inTag = true
            } else if character == ">" {
                inTag = false
            } else if !inTag {
                result.append(character)
            }
        }
        return result
    }
}

// MARK: - 刮削引擎

struct ScrapeOutcome {
    var showCount: Int = 0
    var fileCount: Int = 0
    var matchedCount: Int = 0
    var notes: [String] = []
}

enum ScrapeEngine {
    private static let maxDepth = 5
    private static let maxFiles = 3000

    /// 递归收集某文件夹下全部视频文件（只读文件名，
    /// 不动文件本体）；返回文件 + 所在文件夹名 +
    /// 文件夹链（从刮削根到所在文件夹的名字序列，
    /// 供解析时向上继承剧名，见 ScrapeNameParser）
    static func collectFiles(
        client: FileSourceClient, rootPath: String?, rootName: String
    ) async throws -> [(
        entry: FileEntry, folderName: String, folderChain: [String]
    )] {
        typealias Folder = (
            path: String?, name: String, depth: Int, chain: [String]
        )
        var collected: [(
            entry: FileEntry, folderName: String, folderChain: [String]
        )] = []
        var frontier: [Folder] = [(rootPath, rootName, 0, [rootName])]
        // 已访文件夹（批次 C）：同一 href 只列一次——
        // 网盘快捷方式/符号链接成环时原先会反复列同一
        // 夹直至深度上限，文件还重复入库
        var visited: Set<String> = [rootPath ?? ""]
        // 同层文件夹限流并发列举（批次 C）：原先逐夹串行，
        // 云盘一夹一次往返、大库刮削全耗在等网络；同层
        // 最多 3 路并发（FTP 每路一条连接、云盘接口也
        // 不宜猛打），结果按原顺序合并，分组/排序口径
        // 与串行版一致。任一夹失败仍整批抛错（与原一致，
        // 不静默漏刮）；任务取消时子任务一并取消
        let maxConcurrent = 3
        while !frontier.isEmpty {
            try Task.checkCancellation()
            var nextFrontier: [Folder] = []
            var index = 0
            while index < frontier.count {
                try Task.checkCancellation()
                let chunk = Array(
                    frontier[index..<min(index + maxConcurrent, frontier.count)]
                )
                index += chunk.count
                let listings = try await withThrowingTaskGroup(
                    of: (Int, [FileEntry]).self
                ) { group in
                    for (offset, folder) in chunk.enumerated() {
                        group.addTask {
                            (offset, try await client.list(folder.path))
                        }
                    }
                    var byOffset: [Int: [FileEntry]] = [:]
                    for try await (offset, entries) in group {
                        byOffset[offset] = entries
                    }
                    return chunk.indices.map { byOffset[$0] ?? [] }
                }
                for (folder, entries) in zip(chunk, listings) {
                    for entry in entries {
                        if entry.isDirectory {
                            if folder.depth < maxDepth,
                               visited.insert(entry.href).inserted {
                                nextFrontier.append((
                                    path: entry.href, name: entry.name,
                                    depth: folder.depth + 1,
                                    chain: folder.chain + [entry.name]
                                ))
                            }
                        } else if entry.isVideo {
                            collected.append((
                                entry: entry, folderName: folder.name,
                                folderChain: folder.chain
                            ))
                            if collected.count >= maxFiles {
                                return collected
                            }
                        }
                    }
                }
            }
            frontier = nextFrontier
        }
        return collected
    }

    /// 完整刮削：收集 → 解析分组 → 双源匹配 → 入库。
    /// 已匹配条目默认锁定沿用、只增量更新文件列表
    /// （优化轮 ⑭）；force 为真（手动重刮）才重新匹配
    @MainActor
    static func run(
        source: FileSource, folderRef: String?, folderName: String,
        tmdbKeys: [String], force: Bool = false, library: LibraryStore,
        progress: @escaping (String) -> Void
    ) async -> ScrapeOutcome {
        var outcome = ScrapeOutcome()
        let client = createFileSourceClient(source)
        progress("正在读取「\(folderName)」的文件列表…")
        let files: [(
            entry: FileEntry, folderName: String, folderChain: [String]
        )]
        do {
            files = try await collectFiles(
                client: client, rootPath: folderRef, rootName: folderName
            )
        } catch {
            outcome.notes.append("读取文件列表失败：\(error.localizedDescription)")
            return outcome
        }
        outcome.fileCount = files.count
        guard !files.isEmpty else {
            outcome.notes.append("这个文件夹里没有找到视频文件。")
            return outcome
        }
        if tmdbKeys.isEmpty {
            outcome.notes.append("未填 TMDB Key，本次只用 Bangumi 匹配（真人剧/电影可能匹配不到，可在片库设置里填 Key 后重刮）。")
        }

        // 解析 + 分组：键 = 归一化剧名（抽空用文件夹名）
        struct Group {
            var queryTitle: String
            var items: [(entry: FileEntry, parsed: ScrapeNameParser.Parsed)] = []
        }
        var groups: [String: Group] = [:]
        var groupOrder: [String] = []
        for file in files {
            // 带文件夹链解析（优化轮 ⑫）：数字/季集标
            // 记子文件夹不当剧名，向上继承祖先剧名
            let parsed = ScrapeNameParser.parse(
                fileName: file.entry.name,
                folderChain: file.folderChain
            )
            let key = ScrapeNameParser.normalize(parsed.title)
            let groupKey = key.isEmpty ? "folder:\(file.folderName)" : key
            if groups[groupKey] == nil {
                groups[groupKey] = Group(
                    queryTitle: parsed.title.isEmpty
                        ? ScrapeNameParser.cleanTitle(file.folderName)
                        : parsed.title
                )
                groupOrder.append(groupKey)
            }
            groups[groupKey]?.items.append((file.entry, parsed))
        }

        // 本夹既有条目快照（优化轮 ⑬⑭）：锁定沿用按
        // 检索名认亲；本轮没产出对应分组、但文件全在
        // 本次扫描里的旧条目是被归并掉的旧碎片，轮
        // 末清理（见循环后）
        let preExisting = library.shows(forSource: source.id).filter {
            $0.folderRef == (folderRef ?? "")
        }

        // 既有条目归一化索引（批次 C）：原先每组都对
        // preExisting 逐条 normalize 线性找亲
        let existingByIdentity = Dictionary(
            preExisting.map {
                (ScrapeNameParser.normalize($0.queryTitle), $0)
            },
            uniquingKeysWith: { first, _ in first }
        )
        var tmdbFailedNoted = false
        var unsavedCount = 0
        for groupKey in groupOrder {
            // 取消即停（批次 C）：已入库的先落盘再返回，
            // 不把半成品留在只内存状态
            if Task.isCancelled {
                if unsavedCount > 0 { library.flushSave() }
                outcome.notes.append("刮削已取消。")
                return outcome
            }
            guard let group = groups[groupKey] else { continue }
            var show = ScrapedShow()
            show.sourceId = source.id
            show.folderRef = folderRef ?? ""
            show.folderName = folderName
            show.queryTitle = group.queryTitle
            show.title = group.queryTitle
            // 同源同夹同检索名的既有条目（优化轮 ⑭）：
            // 有就沿用它的 id（详情页按 id 认条目，重
            // 刮不许换 id），已匹配的在下面走锁定沿用
            let existing = existingByIdentity[
                ScrapeNameParser.normalize(group.queryTitle)
            ]
            if let existing {
                show.id = existing.id
            }

            // 集列表先建好（集号 0 的按文件名序在季内补号）
            var episodes: [ScrapedEpisode] = []
            var maxNumberBySeason: [Int: Int] = [:]
            let sortedItems = group.items.sorted {
                $0.entry.name < $1.entry.name
            }
            for item in sortedItems {
                if item.parsed.episode > 0 {
                    maxNumberBySeason[item.parsed.season] =
                        max(maxNumberBySeason[item.parsed.season] ?? 0,
                            item.parsed.episode)
                }
            }
            for item in sortedItems {
                var episode = ScrapedEpisode()
                episode.season = item.parsed.season
                if item.parsed.episode > 0 {
                    episode.number = item.parsed.episode
                } else {
                    let next = (maxNumberBySeason[item.parsed.season] ?? 0) + 1
                    maxNumberBySeason[item.parsed.season] = next
                    episode.number = next
                }
                episode.fileName = item.entry.name
                episode.fileRef = item.entry.href
                episodes.append(episode)
            }
            show.episodes = episodes

            // 锁定沿用（优化轮 ⑭）：已匹配条目（自动匹
            // 配过或手动改绑过）不再重新搜索——元数据
            // 整套沿用、已有集的季/集号/标题按文件绑
            // 定原样保留，只让新文件进列表；手动重刮
            // （force）才落回下面的重新匹配
            if let existing, !existing.metaSource.isEmpty, !force {
                show.title = existing.title
                show.originalTitle = existing.originalTitle
                show.overview = existing.overview
                show.coverURL = existing.coverURL
                show.year = existing.year
                show.metaSource = existing.metaSource
                show.externalId = existing.externalId
                show.mediaKind = existing.mediaKind
                let oldByRef = Dictionary(
                    existing.episodes.map { ($0.fileRef, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                show.episodes = show.episodes.map {
                    oldByRef[$0.fileRef] ?? $0
                }
                DiaryStore.shared.add(
                    "刮削锁定：《\(existing.title)》已匹配过，"
                        + "沿用既有元数据、仅增量更新文件列表"
                )
                outcome.matchedCount += 1
                show.updatedAt = Date()
                library.upsert(show, persist: false)
                unsavedCount += 1
                outcome.showCount += 1
                continue
            }
            // 纯数字检索名不送匹配（优化轮 ⑫）：没有可
            // 继承的剧名时（如直接刮数字文件夹本身），
            // 搜了也永远匹配不到，只建未匹配条目
            if ScrapeNameParser.numericFolderInfo(
                group.queryTitle
            ).isNumeric {
                DiaryStore.shared.add(
                    "刮削跳过匹配：《\(group.queryTitle)》是纯数字名、"
                        + "无可继承的剧名，只建未匹配条目"
                )
                show.updatedAt = Date()
                library.upsert(show, persist: false)
                unsavedCount += 1
                outcome.showCount += 1
                continue
            }

            progress("正在匹配《\(group.queryTitle)》…")
            // 双源匹配 + 集标题
            let search = await MetadataService.searchAll(
                title: group.queryTitle, tmdbKeys: tmdbKeys
            )
            if search.tmdbFailed, !tmdbFailedNoted {
                tmdbFailedNoted = true
                outcome.notes.append("TMDB 连接失败，已自动转 Bangumi 匹配（可在片库设置里检查 Key 或网络后重刮）。")
            }
            var candidate = MetadataService.pick(
                from: search.candidates, queryTitle: group.queryTitle
            )
            if candidate == nil {
                // 换词重试（修复轮 34 刮削优化）：原名没
                // 匹配上时，依次试去季标记名与系列头名
                // （《全球死考：副标题第七季》这类靠头名
                // 才能认亲），命中即止，每部剧最多多搜
                // 两轮；全程留痕方便判读
                var variants: [String] = []
                if let stripped = SeriesSeason.searchQuery(
                    for: group.queryTitle
                ), stripped != group.queryTitle {
                    variants.append(stripped)
                }
                if let head = SeriesSeason.headQuery(for: group.queryTitle),
                   head != group.queryTitle, !variants.contains(head) {
                    variants.append(head)
                }
                for variant in variants {
                    DiaryStore.shared.add(
                        "刮削换词重试：《\(group.queryTitle)》改用「\(variant)」"
                    )
                    let retry = await MetadataService.searchAll(
                        title: variant, tmdbKeys: tmdbKeys
                    )
                    if let hit = MetadataService.pick(
                        from: retry.candidates, queryTitle: variant
                    ) {
                        candidate = hit
                        break
                    }
                }
            }
            if let candidate {
                let titles = await MetadataService.episodeTitles(
                    candidate: candidate, seasons: show.seasons,
                    tmdbKeys: tmdbKeys
                )
                apply(candidate: candidate, titles: titles, to: &show)
                outcome.matchedCount += 1
            }
            show.updatedAt = Date()
            library.upsert(show, persist: false)
            unsavedCount += 1
            outcome.showCount += 1
        }

        // 旧碎片清理（优化轮 ⑬）：旧条目的文件全部出
        // 现在本次扫描里、本轮却没有它的分组，说明
        // 这些文件已被归并进新条目（如旧版按数字文
        // 件夹拆出的「45」条目），删掉防新旧并存
        let scannedRefs = Set(files.map { $0.entry.href })
        let groupIdentities = Set(
            groupOrder.compactMap { key in
                groups[key].map {
                    ScrapeNameParser.normalize($0.queryTitle)
                }
            }
        )
        for old in preExisting {
            let identity = ScrapeNameParser.normalize(old.queryTitle)
            if !identity.isEmpty, groupIdentities.contains(identity) {
                continue
            }
            guard !old.episodes.isEmpty,
                  old.episodes.allSatisfy({
                      scannedRefs.contains($0.fileRef)
                  })
            else { continue }
            DiaryStore.shared.add(
                "刮削归并：旧碎片条目《\(old.title)》的文件已并入新条目，移除"
            )
            library.removeShow(id: old.id, persist: false)
            unsavedCount += 1
        }
        if unsavedCount > 0 { library.flushSave() }
        progress("刮削完成")
        return outcome
    }

    /// 把候选元数据套到一部剧上（自动匹配与手动改绑
    /// 共用）：只换元数据与集标题，文件绑定不动
    static func apply(
        candidate: MetaCandidate,
        titles: [Int: [Int: String]],
        to show: inout ScrapedShow
    ) {
        show.title = candidate.title
        show.originalTitle = candidate.originalTitle
        show.overview = candidate.overview
        show.coverURL = candidate.coverURL
        show.year = candidate.year
        show.metaSource = candidate.source
        show.externalId = candidate.externalId
        show.mediaKind = candidate.kind
        for index in show.episodes.indices {
            let episode = show.episodes[index]
            if let title = titles[episode.season]?[episode.number] {
                show.episodes[index].title = title
            }
        }
    }
}
