import Foundation

// MARK: - 刮削片库（修复轮 27，用户定案）
//
// 文件源按文件夹刮削成片库：递归读文件名（只读名、
// 不动文件）→ 清洗解析剧名/季/集 → TMDB 主源 +
// Bangumi 补动漫双源匹配封面与剧集信息 → 入库供
// 首页文件源页呈海报墙（爆米花式）。匹配可手动纠
// 错改绑（见 LibraryViews 的重新匹配）。TMDB 需
// 用户自填免费 API Key（SettingsStore.tmdbApiKey），
// 没填或不通时自动只走 Bangumi，不卡死刮削。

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

/// 刮削结果入库：同源同文件夹的旧条目整部替换
/// （重刮 = 刷新），手动改绑过的按 id 走 update
func upsert(_ show: ScrapedShow) {
var next = shows.filter {
!($0.sourceId == show.sourceId
&& $0.folderRef == show.folderRef
&& $0.id != show.id)
}
if let index = next.firstIndex(where: { $0.id == show.id}) {
next[index] = show
} else {
next.append(show)
}
shows = next.sorted { $0.title < $1.title}
save()
}

func removeShow(id: String) {
shows.removeAll { $0.id == id}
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
var tmdbKey: String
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
private var watchedFolders: [[String: String]] = []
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
folderName: String, tmdbKey: String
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
folderName: folderName, tmdbKey: tmdbKey
))
queuedScrapeCount = scrapeQueue.count
startScrapeWorkerIfNeeded()
return true
}

private func startScrapeWorkerIfNeeded() {
guard scrapeWorker == nil else { return }
scrapeWorker = Task { [weak self] in
guard let self else { return }
while !self.scrapeQueue.isEmpty {
let job = self.scrapeQueue.removeFirst()
self.queuedScrapeCount = self.scrapeQueue.count
self.activeScrapeJob = job
let jobId = job.id
let outcome = await ScrapeEngine.run(
source: job.source, folderRef: job.folderRef,
folderName: job.folderName, tmdbKey: job.tmdbKey,
library: self
) { [weak self] phase in
self?.updateScrapePhase(jobId: jobId, phase: phase)
}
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
self.scrapeWorker = nil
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

/// 持续回查（修复轮 29）：每次进程生命周期只查一
/// 轮——逐个回查刮过的文件夹，发现库里没有的新
/// 文件就自动入队重刮（整夹重刮、入库整部替换，
/// 幂等）；源离线/读取失败静默跳过，不打扰用户。
/// iOS 杀进程后无法常驻，靠下次打开自动接上
func kickContinuousScrape(
sources: [FileSource], tmdbKey: String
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
folderName: folderName, tmdbKey: tmdbKey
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

private static let noiseTokens: [String] = [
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

private static func firstMatch(
_ pattern: String, in text: String
) -> Match? {
guard let regex = try? NSRegularExpression(pattern: pattern),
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
guard let regex = try? NSRegularExpression(pattern: pattern)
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
    var source: String = ""       // tmdb / bangumi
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
    static func getJSON(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        return (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any] ?? [:]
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
        let (data, _) = try await URLSession.shared.data(for: request)
        return (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any] ?? [:]
    }
}

/// 双源元数据服务（用户定案：TMDB 主 + Bangumi 补
/// 动漫 + 手动纠错）。每源独立失败互不拖累；TMDB
/// 无 Key 或请求失败时上层自动只用 Bangumi 结果
enum MetadataService {
    /// 双源搜索：TMDB 在前（有 Key 才查）、Bangumi
    /// 在后；改绑列表与自动匹配共用
    static func searchAll(
        title: String, tmdbKey: String
    ) async -> (candidates: [MetaCandidate], tmdbFailed: Bool) {
        var candidates: [MetaCandidate] = []
        var tmdbFailed = false
        if !tmdbKey.isEmpty {
            do {
                candidates += try await tmdbSearch(title: title, key: tmdbKey)
            } catch {
                tmdbFailed = true
            }
        }
        if let bangumi = try? await bangumiSearch(title: title) {
            candidates += bangumi
        }
        return (candidates, tmdbFailed)
    }

    /// 自动匹配挑条：标题归一化相等优先（TMDB 先），
    /// 否则 TMDB 第一条，再否则 Bangumi 第一条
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
        return candidates.first
    }

    /// 拉某候选的集标题表：[季: [集: 标题]]
    static func episodeTitles(
        candidate: MetaCandidate, seasons: [Int], tmdbKey: String
    ) async -> [Int: [Int: String]] {
        if candidate.source == "tmdb" {
            guard candidate.kind == "tv" else { return [:] }
            var result: [Int: [Int: String]] = [:]
            for season in seasons {
                guard let url = URL(string:
                    "https://api.themoviedb.org/3/tv/\(candidate.externalId)"
                    + "/season/\(season)?api_key=\(tmdbKey)&language=zh-CN"
                ) else { continue }
                guard let json = try? await ScrapeHTTP.getJSON(url)
                else { continue }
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
    /// 不动文件本体）；返回文件 + 所在文件夹名
    static func collectFiles(
        client: FileSourceClient, rootPath: String?, rootName: String
    ) async throws -> [(entry: FileEntry, folderName: String)] {
        var collected: [(entry: FileEntry, folderName: String)] = []
        var queue: [(path: String?, name: String, depth: Int)] =
            [(rootPath, rootName, 0)]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            let entries = try await client.list(current.path)
            for entry in entries {
                if entry.isDirectory {
                    if current.depth < maxDepth {
                        queue.append((
                            path: entry.href, name: entry.name,
                            depth: current.depth + 1
                        ))
                    }
                } else if entry.isVideo {
                    collected.append((entry: entry, folderName: current.name))
                    if collected.count >= maxFiles { return collected }
                }
            }
        }
        return collected
    }

    /// 完整刮削：收集 → 解析分组 → 双源匹配 → 入库。
    /// 同文件夹重刮整部替换（LibraryStore.upsert 口径）
    @MainActor
    static func run(
        source: FileSource, folderRef: String?, folderName: String,
        tmdbKey: String, library: LibraryStore,
        progress: @escaping (String) -> Void
    ) async -> ScrapeOutcome {
        var outcome = ScrapeOutcome()
        let client = createFileSourceClient(source)
        progress("正在读取「\(folderName)」的文件列表…")
        let files: [(entry: FileEntry, folderName: String)]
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
        if tmdbKey.isEmpty {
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
            let parsed = ScrapeNameParser.parse(
                fileName: file.entry.name, folderName: file.folderName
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

        var tmdbFailedNoted = false
        for groupKey in groupOrder {
            guard let group = groups[groupKey] else { continue }
            progress("正在匹配《\(group.queryTitle)》…")
            var show = ScrapedShow()
            show.sourceId = source.id
            show.folderRef = folderRef ?? ""
            show.folderName = folderName
            show.queryTitle = group.queryTitle
            show.title = group.queryTitle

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

            // 双源匹配 + 集标题
            let search = await MetadataService.searchAll(
                title: group.queryTitle, tmdbKey: tmdbKey
            )
            if search.tmdbFailed, !tmdbFailedNoted {
                tmdbFailedNoted = true
                outcome.notes.append("TMDB 连接失败，已自动转 Bangumi 匹配（可在片库设置里检查 Key 或网络后重刮）。")
            }
            if let candidate = MetadataService.pick(
                from: search.candidates, queryTitle: group.queryTitle
            ) {
                let titles = await MetadataService.episodeTitles(
                    candidate: candidate, seasons: show.seasons,
                    tmdbKey: tmdbKey
                )
                apply(candidate: candidate, titles: titles, to: &show)
                outcome.matchedCount += 1
            }
            show.updatedAt = Date()
            library.upsert(show)
            outcome.showCount += 1
        }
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
