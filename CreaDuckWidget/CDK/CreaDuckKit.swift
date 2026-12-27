// CreaDuckKit 1.13.0（Swift）
// 让 App 只登录一次 api.creaduck.com 就能用中转站的所有模型，不用让用户手填 Key。
// 单文件、只依赖 Foundation / Security，macOS 12+ / iOS 15+。协议见同目录上级的 PROTOCOL.md。
//
// 最少用法：
//   let kit = CreaDuckKit(config: .init(client: "MyApp", scene: "我的翻译器", returnURL: "myapp://connected"))
//   try await kit.connect(open: { NSWorkspace.shared.open($0) })     // 浏览器授权，拿到密钥
//   let text = try await kit.chat(.translate, system: "…", user: "…") // 按「解决方案」自动选模型
import Foundation
import Security

public final class CreaDuckKit: @unchecked Sendable {
    /// 模块版本（写进 CREADUCK-API 的登记文件；宿主 Info.plist 的 CreaDuckKit 标记也写这个）
    public static let version = "1.13.0"

    // MARK: 配置

    public struct Config: Sendable {
        public var client: String              // 应用名，会显示在授权页
        public var scene: String               // 授权页上的用途说明
        public var returnURL: String?          // 授权后「打开 App」按钮回跳的地址，如 myapp://connected
        public var base: String                // 中转站 OpenAI 兼容地址
        public var vendor: String              // "all" = 一把密钥可用所有厂商
        public var plans: [Plan]               // 授权页按版本分页签，让用户顺便选好每一步的模型（最多 3 个）
        public var defaultPlan: String?
        public init(client: String, scene: String, returnURL: String? = nil,
                    base: String = "https://api.creaduck.com/v1", vendor: String = "all",
                    plans: [Plan] = [], defaultPlan: String? = nil) {
            self.client = client; self.scene = scene; self.returnURL = returnURL; self.base = base; self.vendor = vendor
            self.plans = plans; self.defaultPlan = defaultPlan
        }
    }

    /// 版本（实现方式）：这一版要哪几步模型，例如 Pro = [录完再识别, 文字整理]
    public struct Plan: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var needs: [Solution]
        /// 限定这一版某一步只能用哪些厂商，如 [.sttRealtime: ["soniox"]]；原样带给授权页，设置页也只显示这几家
        public var vendors: [Solution: [String]]?
        public init(id: String, name: String, needs: [Solution], vendors: [Solution: [String]]? = nil) {
            self.id = id; self.name = name; self.needs = needs; self.vendors = vendors
        }
    }

    /// 授权页上用户选的版本和每一步的模型；值为 nil 的步骤表示「在软件里用其他服务商」
    public struct Grant: Equatable, Sendable {
        public var plan: String?
        public var models: [Solution: String?]
    }

    /// 模型解决方案：App 只说要什么能力，模块从目录里挑模型
    public enum Solution: String, CaseIterable, Codable, Sendable {
        case chat            // 文字整理 / 对话
        case translate       // 翻译（要快）
        case sttFile         // 录完整段再识别
        case sttRealtime     // 边说边识别（流式）
        case omni            // 直接听语音的大模型
        case tts             // 朗读
        case voiceChat       // 实时语音对话（边说边答、可打断）
        case image           // 图片生成 / 改图
        case video           // 视频生成

        /// 对应 GET /v1/models?type=（实时识别在 stt_rt；老服务器没有就从 stt 里按名字挑）
        public var catalogTypes: [String] {
            switch self {
            case .chat, .translate: return ["chat"]
            case .sttFile: return ["stt"]
            case .sttRealtime: return ["stt_rt", "stt"]
            case .omni: return ["omni"]
            case .tts: return ["tts"]
            case .voiceChat: return ["realtime", "omni"]   // 新中转站单独分类，老的混在 omni 里
            case .image: return ["image"]
            case .video: return ["video"]
            }
        }
    }

    public struct Model: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var type: String
        public var vendor: String
        public var vendorName: String
        public var description: String
        public var recommended: Bool
        /// 服务器标注的适用方案（可选）；没有时按模型名推断
        public var solutions: [String]
        /// 朗读模型的可选音色与默认音色
        public var voices: [String] = []
        public var defaultVoice: String?
        /// 服务器标注（按用途的字典，如 {"translate":"balanced"} / {"chat":0}）
        public var ranks: [String: Int] = [:]
        public var picks: [String: String] = [:]
        /// 当前用途下的厂商排序（小的在前）和档位 cheap / balanced / quality；catalog 里已按方案换算好
        public var rank: Int?
        public var pick: String?
        func resolved(for s: Solution) -> Model {
            var m = self
            m.rank = ranks[s.rawValue] ?? (s == .translate ? ranks["chat"] : nil) ?? ranks["*"]
            m.pick = picks[s.rawValue] ?? picks["*"]
            return m
        }
    }

    public struct Account: Equatable, Sendable {
        public var email: String
        public var available: Double?
        public var lowBalance: Bool
        public var topupURL: String?
        /// gitmefive 订阅（不含 CreaChat）；老中转站没有这个字段时为 nil
        public var subscription: Subscription? = nil
    }
    public struct Subscription: Equatable, Sendable {
        public var active: Bool
        public var plan: String
        public var expiresAt: String?
    }
    /// 是不是 gitmefive 订阅用户（广告模块等用它判断免广告）
    public var isSubscriber: Bool { account?.subscription?.active == true }

    public enum KitError: LocalizedError {
        case notConnected, notAvailable(Solution), denied, expired, claimed, server(Int, String), empty, badURL, hubLogin
        public var errorDescription: String? {
            switch self {
            case .notConnected: return "还没登录 CreaDuck"
            case .notAvailable(let s): return "中转站暂时没有可用的「\(s.rawValue)」模型"
            case .denied: return "你在浏览器里取消了授权"
            case .expired: return "授权超时了，请再试一次"
            case .claimed: return "这次授权的密钥已经被取走了，请再试一次"
            case .server(let c, let m): return c == 0 ? m : "中转站出错（\(c)）：\(m)"
            case .empty: return "模型没有返回内容"
            case .badURL: return "接口地址不对"
            case .hubLogin: return "请在 CREADUCK-API 登录，登录后这里会自动同步"
            }
        }
        /// 中转站返回的 HTTP 状态码（不是 HTTP 错误时为 nil）
        public var httpStatus: Int? { if case .server(let c, _) = self, c > 0 { return c }; return nil }
        /// 统一的出错原因，方便宿主分别提示：unauthorized（密钥失效，重新登录）、insufficientBalance（积分不够，去充值）、
        /// forbidden（订阅到期或被拒）、rateLimited（额度用完或上游限流，稍后再试）、upstream（上游不可用，稍后再试）、badRequest
        public var reason: String? {
            switch httpStatus {
            case 401?: return "unauthorized"
            case 402?: return "insufficientBalance"
            case 403?: return "forbidden"
            case 429?: return "rateLimited"
            case 400?, 404?, 413?, 422?: return "badRequest"
            case let c? where c >= 500: return "upstream"
            default: return nil
            }
        }
    }

    // MARK: 密钥保存（默认钥匙串，可换成 App 自己的存法）

    public protocol KeyStore: AnyObject {
        func load() -> String?
        func save(_ key: String?)
    }

    public final class KeychainStore: KeyStore {
        let service: String
        public init(service: String) { self.service = service }
        private var query: [String: Any] {
            [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "api_key"]
        }
        public func load() -> String? {
            var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        public func save(_ key: String?) {
            SecItemDelete(query as CFDictionary)
            guard let key, !key.isEmpty else { return }
            var q = query; q[kSecValueData as String] = Data(key.utf8)
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    // MARK: 状态

    public let config: Config
    public let store: KeyStore
    public private(set) var base: String { get { locked { _base } } set { locked { _base = newValue } } }
    private var _base: String
    public private(set) var account: Account? { get { locked { _account } } set { locked { _account = newValue } } }
    private var _account: Account?
    public private(set) var catalog: [Solution: [Model]] { get { locked { _catalog } } set { locked { _catalog = newValue } } }
    private var _catalog: [Solution: [Model]] = [:]
    /// 最近一次授权时用户在授权页上选的版本和模型（服务器支持时才有）
    public private(set) var grant: Grant? { get { locked { _grant } } set { locked { _grant = newValue } } }
    private var _grant: Grant?
    /// 用户手动选过的模型（按方案）；为空就用推荐
    public var choices: [Solution: String] { get { locked { _choices } } set { locked { _choices = newValue } } }
    private var _choices: [Solution: String] = [:]
    /// 授权页回跳时调用 wake()，轮询会立刻查一次
    private var wakeFlag: Bool { get { locked { _wakeFlag } } set { locked { _wakeFlag = newValue } } }
    private var _wakeFlag = false
    private var dataURIModels: Set<String> { get { locked { _dataURIModels } } set { locked { _dataURIModels = newValue } } }
    private var _dataURIModels = Set<String>()
    private let session: URLSession
    /// 账户、目录、回调等可变状态都经这把锁读写（后台刷新积分、调用模型和界面线程会同时碰到，1.13.0）
    private let stateLock = NSRecursiveLock()
    @inline(__always) private func locked<T>(_ f: () throws -> T) rethrows -> T { stateLock.lock(); defer { stateLock.unlock() }; return try f() }

    public init(config: Config, store: KeyStore? = nil, session: URLSession = .shared) {
        self.config = config
        self.store = store ?? KeychainStore(service: "creaduck.\(config.client)")
        self.session = session
        var b = config.base.trimmingCharacters(in: .whitespaces)
        while b.hasSuffix("/") { b.removeLast() }
        self._base = b
    }

    public var key: String? { store.load().flatMap { $0.isEmpty ? nil : $0 } }
    public var isConnected: Bool { key != nil }
    private var root: String { base.hasSuffix("/v1") ? String(base.dropLast(3)) : base }

    // MARK: 登录（设备授权）

    public struct Pending: Sendable { public var userCode: String; public var verifyURL: URL }

    /// 一键登录：开浏览器授权页，轮询直到拿到密钥。onPending 用来在界面上显示验证码。
    @discardableResult
    public func connect(open: @escaping (URL) -> Void, onPending: ((Pending) -> Void)? = nil) async throws -> Account {
        onUserSignIn?()   // 用户主动点登录：清掉「用户自己退出」的记号
        // 装了 CREADUCK-API 时登录跟着它走（CreaDuckHub.followAccount 会设好 beforeConnect）
        if let gate = beforeConnect {
            switch await gate() {
            case .managed where key != nil:
                if let a = account { return a }
                if let a = await refreshAccount() { return a }
                throw KitError.hubLogin
            case .managed, .needLogin: throw KitError.hubLogin
            case .standalone: break
            }
        }
        var body: [String: Any] = ["client": config.client, "scene": config.scene, "vendor": config.vendor]
        if let r = config.returnURL { body["return_url"] = r }
        if !config.plans.isEmpty {
            body["plans"] = config.plans.prefix(3).map { p -> [String: Any] in
                var o: [String: Any] = ["id": p.id, "name": p.name, "needs": p.needs.map(\.rawValue)]
                if let v = p.vendors, !v.isEmpty { o["vendors"] = Dictionary(uniqueKeysWithValues: v.map { ($0.key.rawValue, $0.value) }) }
                return o
            }
        }
        if let d = config.defaultPlan { body["default_plan"] = d }
        let start = try await post(root + "/device/start", json: body)
        guard let code = start["device_code"] as? String, let urlS = start["verify_url"] as? String, let url = URL(string: urlS) else {
            throw KitError.server(0, "服务器没有返回授权地址")
        }
        onPending?(Pending(userCode: start["user_code"] as? String ?? "", verifyURL: url))
        open(url)
        let interval = max(1.0, num(start["interval"]) ?? 2)
        let deadline = Date().addingTimeInterval(num(start["expires_in"]) ?? 600)
        while Date() < deadline {
            var waited = 0.0
            while waited < interval && !wakeFlag { try await Task.sleep(nanoseconds: 100_000_000); waited += 0.1 }
            wakeFlag = false
            let r = try await post(root + "/device/poll", json: ["device_code": code])
            switch r["status"] as? String {
            case "ok":
                guard let k = r["api_key"] as? String, !k.isEmpty else { throw KitError.server(0, "服务器没有返回密钥") }
                if let b = r["base_url"] as? String, !b.isEmpty { base = b.hasSuffix("/") ? String(b.dropLast()) : b }
                store.save(k)
                account = Account(email: r["email"] as? String ?? "", available: nil, lowBalance: false, topupURL: r["topup_url"] as? String)
                var picked: [Solution: String?] = [:]
                for (k, v) in (r["models"] as? [String: String]) ?? [:] {
                    guard let sol = Solution(rawValue: k) else { continue }
                    picked[sol] = v == "custom" ? String?.none : v
                    if v != "custom" { choices[sol] = v }
                }
                grant = Grant(plan: r["plan"] as? String, models: picked)
                _ = try? await refresh()
                return account!
            case "denied": throw KitError.denied
            case "claimed": throw KitError.claimed
            case "expired": throw KitError.expired
            default: continue
            }
        }
        throw KitError.expired
    }

    /// 授权页的「打开 App」按钮回跳时调用
    public func wake() { wakeFlag = true }

    /// 手动设置密钥（老用户迁移、或高级设置里粘贴）
    public func setKey(_ k: String?, base newBase: String? = nil) {
        store.save(k)
        if let newBase, !newBase.isEmpty { base = newBase.hasSuffix("/") ? String(newBase.dropLast()) : newBase }
    }

    // MARK: 登录跟着 CREADUCK-API 走

    /// CREADUCK-API 管理登录的状态
    public enum HubState: String, Sendable { case standalone, managed, needLogin }
    /// 装了 CREADUCK-API 时由 CreaDuckHub.followAccount 设好：connect() 前先跟随它的账号
    public var beforeConnect: (@Sendable () async -> HubState)? { get { locked { _beforeConnect } } set { locked { _beforeConnect = newValue } } }
    private var _beforeConnect: (@Sendable () async -> HubState)?
    /// CREADUCK-API 管理登录时的状态和邮箱（设置页据此把登录按钮换成「由 CREADUCK-API 管理」）
    public var hub: (state: HubState, email: String?)? { get { locked { _hub } } set { locked { _hub = newValue } } }
    private var _hub: (state: HubState, email: String?)?

    public struct HubFollow: Sendable {
        public enum Result: String, Sendable { case same, switched, loggedOut, standalone, error }
        public var result: Result
        public var email: String?
        public var managed: Bool
        public var error: String?
    }

    /// 跟随 CREADUCK-API 的账号（一般不直接调，用 CreaDuckHub.followAccount）。
    /// hubKey：CREADUCK-API 的密钥（hub.key），没登录传 nil；managed：当前密钥是不是之前由 CREADUCK-API 发的。
    /// hub 密钥只用来查账号和换发软件自己的密钥，调用模型一律用软件自己的密钥（用量按软件区分）。
    public func followHub(hubKey: String?, managed: Bool) async -> HubFollow {
        enum Who { case email(String?), failed(String) }
        func emailOf(_ k: String) async -> Who {
            do { return .email((try await get(base + "/account", key: k))["email"] as? String) }
            catch KitError.server(let c, _) where c == 401 || c == 403 { return .email(nil) }
            catch { return .failed(error.localizedDescription) }
        }
        var hubEmail: String?
        if let hubKey, !hubKey.isEmpty {
            switch await emailOf(hubKey) {
            case .failed(let m): return HubFollow(result: .error, email: nil, managed: managed, error: m)
            case .email(let e): hubEmail = (e?.isEmpty ?? true) ? nil : e
            }
        }
        guard let hubEmail else {   // CREADUCK-API 没登录（或它的密钥失效）：它发的密钥一并断开，软件自己登录的不动
            if managed && key != nil { await disconnect(userInitiated: false) }
            return HubFollow(result: managed ? .loggedOut : .standalone, email: nil, managed: false)
        }
        let old = key
        if let old {
            switch await emailOf(old) {
            case .failed(let m): return HubFollow(result: .error, email: hubEmail, managed: managed, error: m)
            case .email(let e):
                if let e, e.lowercased() == hubEmail.lowercased() { return HubFollow(result: .same, email: hubEmail, managed: managed) }
            }
        }
        let r: [String: Any]
        do { r = try await post(base + "/account/app-key", json: ["client": config.client, "scene": config.scene, "vendor": config.vendor], key: hubKey) }
        catch { return HubFollow(result: .error, email: hubEmail, managed: managed, error: error.localizedDescription) }
        guard let k = r["api_key"] as? String, !k.isEmpty else { return HubFollow(result: .error, email: hubEmail, managed: managed, error: "服务器没有返回密钥") }
        if old != nil { await disconnect(userInitiated: false) }   // 作废原来那个账号的密钥
        setKey(k, base: r["base_url"] as? String)
        let email = (r["email"] as? String) ?? hubEmail
        account = Account(email: email, available: nil, lowBalance: false, topupURL: r["topup_url"] as? String)
        _ = try? await refresh()
        return HubFollow(result: .switched, email: email, managed: true)
    }

    /// 断开：服务器上作废这把密钥，并删除本地保存。
    /// userInitiated 默认 true，表示用户在软件里自己退出：跟随 CREADUCK-API 时会记住，下次启动不自动登录，直到再调 connect()。
    /// CDK 内部换账号、跟着 CREADUCK-API 退出时传 false。
    public func disconnect(userInitiated: Bool = true) async {
        if let k = key { _ = try? await post(base + "/account/revoke", json: [:], key: k) }
        store.save(nil)
        account = nil; catalog = [:]; accountError = nil
        if userInitiated { onUserSignOut?() }
    }
    /// 用户自己退出时调用（CreaDuckHub.followAccount 用它记住，下次启动不自动登录）
    public var onUserSignOut: (() -> Void)? { get { locked { _onUserSignOut } } set { locked { _onUserSignOut = newValue } } }
    private var _onUserSignOut: (() -> Void)?
    /// 用户主动 connect() 时调用（清掉上面的记号，恢复跟随）
    public var onUserSignIn: (() -> Void)? { get { locked { _onUserSignIn } } set { locked { _onUserSignIn = newValue } } }
    private var _onUserSignIn: (() -> Void)?
    /// 最近一次刷新积分失败的原因，成功后清空
    public private(set) var accountError: Error? { get { locked { _accountError } } set { locked { _accountError = newValue } } }
    private var _accountError: Error?

    // MARK: 账户与目录

    /// 积分变了就回调（每次经 CreaDuck 调用模型后自动刷新）；在后台线程调用，界面更新请切回主线程
    public var onAccountChange: ((Account) -> Void)? { get { locked { _onAccountChange } } set { locked { _onAccountChange = newValue } } }
    private var _onAccountChange: ((Account) -> Void)?

    /// 积分提醒：跌破 lowBalanceThreshold 时提醒一次（.low），用完时再提醒一次（.empty）；充值回到线上后重新计
    public struct BalanceAlert: Equatable, Sendable {
        public enum Kind: String, Sendable { case low, empty }
        public var kind: Kind
        public var available: Double
    }
    public var lowBalanceThreshold: Double { get { locked { _lowBalanceThreshold } } set { locked { _lowBalanceThreshold = newValue } } }
    private var _lowBalanceThreshold: Double = 5
    /// 需要提醒时回调（后台线程）；macOS 宿主直接交给 CDKBalanceAlert.show(...)
    public var onLowBalance: ((BalanceAlert) -> Void)? { get { locked { _onLowBalance } } set { locked { _onLowBalance = newValue } } }
    private var _onLowBalance: ((BalanceAlert) -> Void)?
    /// 积分回到线上（充值后）回调，用来收起角标
    public var onBalanceRestored: (() -> Void)? { get { locked { _onBalanceRestored } } set { locked { _onBalanceRestored = newValue } } }
    private var _onBalanceRestored: (() -> Void)?
    private var alerted: BalanceAlert.Kind? { get { locked { _alerted } } set { locked { _alerted = newValue } } }
    private var _alerted: BalanceAlert.Kind?

    /// 按当前积分判断要不要提醒（每次刷新积分后自动调用；宿主一般不用自己调）
    @discardableResult
    public func checkBalance(_ available: Double?) -> BalanceAlert? {
        guard let v = available else { return nil }
        // 判断和改写在锁里一次做完，回调放在锁外（回调里可能再读 kit）
        enum Act { case none, restored(() -> Void), alert(BalanceAlert, ((BalanceAlert) -> Void)?) }
        let act: Act = locked {
            if v >= _lowBalanceThreshold {
                if _alerted != nil { _alerted = nil; return _onBalanceRestored.map { .restored($0) } ?? .none }
                return .none
            }
            let kind: BalanceAlert.Kind = v <= 0 ? .empty : .low
            if _alerted == kind || (_alerted == .empty && kind == .low) { return .none }
            _alerted = kind
            return .alert(BalanceAlert(kind: kind, available: max(0, v)), _onLowBalance)
        }
        switch act {
        case .none: return nil
        case .restored(let f): f(); return nil
        case .alert(let a, let f): f?(a); return a
        }
    }

    /// 只刷新积分（不拉模型目录）。每次经 CreaDuck 调用模型后会自动调用；实时识别连接关掉后宿主也调一次
    @discardableResult
    public func refreshAccount() async -> Account? {
        guard let k = key else { return nil }
        return await fetchAccount(k)
    }

    /// 刷新积分；strict 为 true 时失败直接抛错（断网是 URLError，密钥失效是 KitError.server(401, …)，reason 为 unauthorized）。
    /// 不论 strict，失败原因都放在 accountError。
    @discardableResult
    public func refreshAccount(strict: Bool) async throws -> Account? {
        guard let k = key else { if strict { throw KitError.notConnected }; return nil }
        do { return try await fetchAccountStrict(k) }
        catch { if strict { throw error }; return account }
    }

    private func fetchAccount(_ k: String) async -> Account? {
        (try? await fetchAccountStrict(k)) ?? account
    }

    private func fetchAccountStrict(_ k: String) async throws -> Account {
        let a: [String: Any]
        do { a = try await get(base + "/account", key: k) } catch { accountError = error; throw error }
        // 读旧值、写新值在锁里一次做完（generateImage 后的后台刷新和别的刷新会同时到这里）
        let (now, changed, cb): (Account, Bool, ((Account) -> Void)?) = locked {
        _accountError = nil
        let before = _account
        let now = Account(email: (a["email"] as? String) ?? before?.email ?? "",
                          available: num(a["available"]) ?? num(a["balance"]),
                          lowBalance: a["low_balance"] as? Bool ?? false,
                          topupURL: (a["topup_url"] as? String) ?? before?.topupURL,
                          subscription: (a["subscription"] as? [String: Any]).map {
                              Subscription(active: $0["active"] as? Bool ?? false, plan: $0["plan"] as? String ?? "", expiresAt: $0["expires_at"] as? String) })
        _account = now
        let changed = before == nil || before?.available != now.available || before?.lowBalance != now.lowBalance
            || (before?.subscription?.active == true) != (now.subscription?.active == true)
        return (now, changed, _onAccountChange)
        }
        checkBalance(now.available)
        if changed { cb?(now) }
        return now
    }

    /// 调用结束（成功或失败）后在后台刷新积分，不耽误返回结果
    private func afterCall(_ t: Target) {
        guard t.relay else { return }
        Task { [weak self] in _ = await self?.refreshAccount() }
    }

    /// 刷新积分和各方案的模型目录
    @discardableResult
    public func refresh(_ solutions: [Solution] = Solution.allCases) async throws -> Account? {
        guard let k = key else { throw KitError.notConnected }
        _ = await fetchAccount(k)
        var byType: [String: [Model]] = [:]
        for t in Set(solutions.flatMap(\.catalogTypes)) { byType[t] = (try? await models(type: t, key: k)) ?? [] }
        for s in solutions {
            var seen = Set<String>()
            catalog[s] = s.catalogTypes.flatMap { byType[$0] ?? [] }.filter { seen.insert($0.id).inserted && Self.fits($0, s) }.map { $0.resolved(for: s) }
        }
        return account
    }

    /// 充值页地址（浏览器打开即可）
    public var topupURL: URL? { URL(string: account?.topupURL ?? (root + "/topup")) }

    /// 某方案该用的模型：用户选的 > 服务器推荐 > 按名字最合适的
    public func model(for s: Solution) -> String? {
        let list = catalog[s] ?? []
        if let c = choices[s], list.contains(where: { $0.id == c }) { return c }
        return Self.rank(list, for: s).first?.id
    }

    // MARK: 版本限定厂商（Plan.vendors）

    /// 模型是否属于这几家厂商（厂商 id 相同，或模型名里带厂商名）；allowed 为空表示不限
    public static func vendorAllowed(_ allowed: [String]?, _ m: Model) -> Bool {
        guard let a = allowed, !a.isEmpty else { return true }
        let v = m.vendor.lowercased(), id = m.id.lowercased()
        return a.contains { let x = $0.lowercased(); return v == x || id.contains(x) }
    }
    /// 限定厂商后的目录、厂商按钮、推荐
    public func catalog(for s: Solution, allowing a: [String]?) -> [Model] { (catalog[s] ?? []).filter { Self.vendorAllowed(a, $0) } }
    public func picks(for s: Solution, allowing a: [String]?, vendors: Int = 3, options: Int = 3) -> [VendorPick] {
        Self.picks(catalog(for: s, allowing: a), for: s, vendors: vendors, options: options)
    }
    public func featured(for s: Solution, allowing a: [String]?) -> [Option] { featured(for: s).filter { Self.vendorAllowed(a, $0.model) } }
    /// 限定厂商后的默认模型：用户选的 > 推荐的均衡 / 便宜 / 质量 > 各厂商同样顺序 > 第一个
    public func model(for s: Solution, allowing a: [String]?) -> String? {
        let list = catalog(for: s, allowing: a)
        if let m = model(for: s), list.contains(where: { $0.id == m }) { return m }
        let order: [PickKind] = [.balanced, .cheap, .quality]
        let feat = featured(for: s, allowing: a)
        for k in order { if let o = feat.first(where: { $0.kind == k }) { return o.model.id } }
        for v in picks(for: s, allowing: a) { for k in order { if let o = v.options.first(where: { $0.kind == k }) { return o.model.id } } }
        return list.first?.id
    }
    /// 中转站没给模型说明时的档位说明（宿主翻译后显示在所选模型下面）
    public static let tierReason: [PickKind: String] = [
        .cheap: "这一档最省积分，适合大量使用。", .balanced: "速度和效果兼顾，大多数情况用它就够了。", .quality: "效果最好，也最费积分。",
    ]

    /// 方案是否可用（目录里有模型）
    public func available(_ s: Solution) -> Bool { model(for: s) != nil }

    // MARK: 每一步用哪个模型（CreaDuck 或其他服务商）

    /// 一步的选择：用 CreaDuck 的哪个模型，或改用其他服务商（宿主保存，Codable）
    public struct Selection: Codable, Equatable, Sendable {
        public enum Source: String, Codable, Sendable { case creaduck, custom }
        public var source: Source
        public var model: String?        // CreaDuck 模型 id；为空就按推荐
        public var endpoint: String?     // 其他服务商的 id（宿主自己定）
        public init(source: Source = .creaduck, model: String? = nil, endpoint: String? = nil) {
            self.source = source; self.model = model; self.endpoint = endpoint
        }
        public static let recommended = Selection()
    }

    public enum Proto: String, Codable, CaseIterable, Sendable { case openai, anthropic }

    /// 其他服务商的接口（Key 不在这里，由宿主的 resolver 一起给）
    public struct Endpoint: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var proto: Proto
        public var base: String
        public var model: String
        public init(id: String, name: String, proto: Proto = .openai, base: String, model: String) {
            self.id = id; self.name = name; self.proto = proto; self.base = base; self.model = model
        }
    }

    /// 宿主提供：按 id 找到其他服务商的接口和 Key
    public var endpointResolver: ((String) -> (Endpoint, String?)?)? { get { locked { _endpointResolver } } set { locked { _endpointResolver = newValue } } }
    private var _endpointResolver: ((String) -> (Endpoint, String?)?)?

    /// 实际要调用的地址
    struct Target { var base: String; var key: String?; var model: String; var proto: Proto; var relay: Bool }

    func target(_ s: Solution, via: Selection?, model: String?) throws -> Target {
        if let via, via.source == .custom {
            guard let id = via.endpoint, let (e, k) = endpointResolver?(id) else { throw KitError.server(0, "没有找到这个服务商的设置") }
            guard ![.sttRealtime, .voiceChat, .image, .video].contains(s) else { throw KitError.notAvailable(s) }
            var b = e.base.trimmingCharacters(in: .whitespaces); while b.hasSuffix("/") { b.removeLast() }
            return Target(base: b, key: k, model: model ?? e.model, proto: e.proto, relay: false)
        }
        guard let k = key else { throw KitError.notConnected }
        guard let m = model ?? via?.model.flatMap({ id in (catalog[s] ?? []).contains { $0.id == id } ? id : nil }) ?? self.model(for: s)
        else { throw KitError.notAvailable(s) }
        return Target(base: base, key: k, model: m, proto: .openai, relay: true)
    }

    // MARK: 调用

    /// 文字对话（chat / translate 方案）；via 指定这一步的选择，model 直接指定模型
    public func chat(_ s: Solution = .chat, via: Selection? = nil, system: String, user: String, model: String? = nil,
                     temperature: Double = 0.3, timeout: TimeInterval = 40) async throws -> String {
        let t = try target(s, via: via, model: model)
        defer { afterCall(t) }
        if t.proto == .anthropic {
            var req = try request(t.base + "/messages", key: nil, timeout: timeout)
            if let k = t.key { req.setValue(k, forHTTPHeaderField: "x-api-key") }
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": t.model, "max_tokens": 4096, "temperature": temperature, "system": system,
                "messages": [["role": "user", "content": user]]] as [String: Any])
            let j = try await send(req)
            let out = ((j["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined()
            return try Self.message(["choices": [["message": ["content": out]]]])
        }
        var body: [String: Any] = ["model": t.model, "temperature": temperature, "stream": false,
                                   "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        if Self.isDeepSeek(t.model) || t.base.contains("deepseek.com") { body["thinking"] = ["type": "disabled"] }   // V4 默认开思考，关掉才快
        var req = try request(t.base + "/chat/completions", key: t.key, timeout: timeout)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try Self.message(try await send(req))
    }

    /// 多轮对话：messages 用 OpenAI 格式（role: system / user / assistant，content 可以是文字，也可以是带 image_url 的数组），原样转发
    public func chat(_ s: Solution = .chat, via: Selection? = nil, messages: [[String: Any]], model: String? = nil,
                     temperature: Double = 0.3, timeout: TimeInterval = 40) async throws -> String {
        let t = try target(s, via: via, model: model)
        defer { afterCall(t) }
        let req = try chatRequest(t, messages: messages, temperature: temperature, stream: false, timeout: timeout)
        let j = try await send(req)
        if t.proto == .anthropic {
            let out = ((j["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined()
            return try Self.message(["choices": [["message": ["content": out]]]])
        }
        return try Self.message(j)
    }

    /// 流式回答：一段一段吐出文字。取消所在的 Task（或不再迭代）就会停止请求。
    ///   for try await piece in kit.chatStream(messages: [["role": "user", "content": "你好"]]) { print(piece, terminator: "") }
    public func chatStream(_ s: Solution = .chat, via: Selection? = nil, messages: [[String: Any]], model: String? = nil,
                           temperature: Double = 0.3, timeout: TimeInterval = 120) -> AsyncThrowingStream<String, Error> {
        struct Box: @unchecked Sendable { let messages: [[String: Any]] }
        let box = Box(messages: messages)
        return AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let t = try self.target(s, via: via, model: model)
                    defer { self.afterCall(t) }
                    if t.proto == .anthropic {   // 其他服务商的 Anthropic 接口：一次性返回
                        cont.yield(try await self.chat(s, via: via, messages: box.messages, model: model, temperature: temperature, timeout: timeout))
                        cont.finish(); return
                    }
                    let req = try self.chatRequest(t, messages: box.messages, temperature: temperature, stream: true, timeout: timeout)
                    let (bytes, resp) = try await self.session.bytes(for: req)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(code) else {
                        var data = Data(); for try await b in bytes { data.append(b); if data.count > 4096 { break } }
                        if code == 402, t.relay { self.checkBalance(0) }
                        throw Self.error(code, data)
                    }
                    var inThink = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let d = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if d == "[DONE]" { break }
                        guard let j = (try? JSONSerialization.jsonObject(with: Data(d.utf8))) as? [String: Any],
                              let delta = ((j["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any])?["content"] as? String,
                              !delta.isEmpty else { continue }
                        var piece = delta
                        if piece.contains("<think>") { inThink = true }
                        if inThink { if let r = piece.range(of: "</think>") { inThink = false; piece = String(piece[r.upperBound...]) } else { continue } }
                        if !piece.isEmpty { cont.yield(piece) }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    private func chatRequest(_ t: Target, messages: [[String: Any]], temperature: Double, stream: Bool, timeout: TimeInterval) throws -> URLRequest {
        if t.proto == .anthropic {
            var req = try request(t.base + "/messages", key: nil, timeout: timeout)
            if let k = t.key { req.setValue(k, forHTTPHeaderField: "x-api-key") }
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let system = messages.filter { $0["role"] as? String == "system" }.compactMap { $0["content"] as? String }.joined(separator: "\n")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": t.model, "max_tokens": 4096, "temperature": temperature, "system": system,
                "messages": messages.filter { $0["role"] as? String != "system" }] as [String: Any])
            return req
        }
        var body: [String: Any] = ["model": t.model, "temperature": temperature, "stream": stream, "messages": messages]
        if Self.isDeepSeek(t.model) || t.base.contains("deepseek.com") { body["thinking"] = ["type": "disabled"] }   // V4 默认开思考，关掉才快
        var req = try request(t.base + "/chat/completions", key: t.key, timeout: timeout)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    /// 录完再识别：上传一段音频（wav / mp3 / m4a…）
    public func transcribe(_ audio: Data, via: Selection? = nil, filename: String = "audio.wav", mime: String = "audio/wav",
                           language: String? = nil, model: String? = nil) async throws -> String {
        let t = try target(.sttFile, via: via, model: model)
        defer { afterCall(t) }
        let boundary = "creaduck-\(UUID().uuidString)"
        var body = Data()
        func field(_ n: String, _ v: String) { body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(n)\"\r\n\r\n\(v)\r\n".utf8)) }
        field("model", t.model)
        if let language, !language.isEmpty { field("language", String(language.prefix(2))) }
        field("response_format", "json")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8))
        body.append(audio); body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var req = try request(t.base + "/audio/transcriptions", key: t.key, timeout: 60)
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let j = try await send(req)
        return ((j["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 直接把音频交给语音大模型（omni 方案）
    public func chatAudio(via: Selection? = nil, system: String, text: String, audio: Data, format: String = "wav", model: String? = nil) async throws -> String {
        let t = try target(.omni, via: via, model: model)
        defer { afterCall(t) }
        func body(_ data: String) throws -> Data {
            let content: [[String: Any]] = [
                ["type": "input_audio", "input_audio": ["data": data, "format": format]],
                ["type": "text", "text": text],
            ]
            return try JSONSerialization.data(withJSONObject: ["model": t.model, "stream": false, "modalities": ["text"],
                "messages": [["role": "system", "content": system], ["role": "user", "content": content]]] as [String: Any])
        }
        var req = try request(t.base + "/chat/completions", key: t.key, timeout: 60)
        let b64 = audio.base64EncodedString()
        if dataURIModels.contains(t.model) { req.httpBody = try body("data:;base64," + b64); return try Self.message(try await send(req)) }
        req.httpBody = try body(b64)
        do { return try Self.message(try await send(req)) }
        catch KitError.server(400, let m) where m.contains("URL") {
            // 通义千问等要求 data URI 形式；记住，下次直接这样发
            dataURIModels.insert(t.model)
            req.httpBody = try body("data:;base64," + b64)
            return try Self.message(try await send(req))
        }
    }

    /// 朗读（tts 方案）：返回音频数据
    public func speak(_ text: String, via: Selection? = nil, voice: String? = nil, format: String = "mp3", model: String? = nil) async throws -> Data {
        let t = try target(.tts, via: via, model: model)
        defer { afterCall(t) }
        var req = try request(t.base + "/audio/speech", key: t.key, timeout: 60)
        var body: [String: Any] = ["model": t.model, "input": text, "response_format": format]
        if let voice { body["voice"] = voice }   // 不给就用中转站为该模型配的默认音色
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Self.error(code, data) }
        return data
    }

    /// 边说边识别的连接地址：wss://…/v1/realtime/transcribe?model=…（只有 CreaDuck）
    /// 鉴权用 Authorization: Bearer 头；收发格式见 PROTOCOL.md。
    public func realtimeRequest(via: Selection? = nil, language: String? = nil, model: String? = nil) throws -> URLRequest {
        let t = try target(.sttRealtime, via: via, model: model)
        var c = URLComponents(string: t.base.replacingOccurrences(of: "https://", with: "wss://").replacingOccurrences(of: "http://", with: "ws://") + "/realtime/transcribe")
        c?.queryItems = [URLQueryItem(name: "model", value: t.model)] + (language.map { [URLQueryItem(name: "language", value: $0)] } ?? [])
        guard let u = c?.url else { throw KitError.badURL }
        var req = URLRequest(url: u)
        if let k = t.key { req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
        return req
    }

    // MARK: 图片生成（文生图、带参考图改图）

    /// 图片模型目录：GET /v1/models?type=image（以中转站实时目录为准）
    public func imageModels() async throws -> [Model] {
        guard let k = key else { throw KitError.notConnected }
        let list = try await models(type: "image", key: k)
        imageCatalog = list
        return list
    }
    public private(set) var imageCatalog: [Model] { get { locked { _imageCatalog } } set { locked { _imageCatalog = newValue } } }
    private var _imageCatalog: [Model] = []

    public struct GeneratedImage: Sendable { public var url: String?; public var b64: String?; public var size: String? }
    public struct ImageResult: Sendable { public var model: String; public var images: [GeneratedImage]; public var generated: Int? }

    /// 生成图片：POST /v1/images/generations（同步）。带 image（参考图 URL 或 data URI，可多张）就是改图；不支持 mask。
    /// size 如 "2048x2048" 或 "2K"；sequential 为 true 时一次出一组（最多 15 张）。按张计费。
    public func generateImage(prompt: String, model: String? = nil, size: String? = nil, n: Int? = nil, image: [String]? = nil,
                              responseFormat: String = "url", sequential: Bool = false, timeout: TimeInterval = 180) async throws -> ImageResult {
        guard let k = key else { throw KitError.notConnected }
        var m = model ?? (catalog[.image]?.isEmpty == false ? self.model(for: .image) : nil)
        if m == nil {
            let list = imageCatalog.isEmpty ? try await imageModels() : imageCatalog
            guard let first = list.first else { throw KitError.server(0, "中转站暂时没有可用的图片模型") }
            m = first.id
        }
        var body: [String: Any] = ["model": m!, "prompt": prompt, "response_format": responseFormat]
        if let size { body["size"] = size }
        if let n { body["n"] = n }
        if let image { body["image"] = image.count == 1 ? image[0] as Any : image as Any }
        if sequential { body["sequential_image_generation"] = "auto" }
        defer { Task { _ = await refreshAccount() } }
        let j = try await post(base + "/images/generations", json: body, key: k, timeout: timeout)
        let imgs = ((j["data"] as? [[String: Any]]) ?? []).map { GeneratedImage(url: $0["url"] as? String, b64: $0["b64_json"] as? String, size: $0["size"] as? String) }
        return ImageResult(model: (j["model"] as? String) ?? m!, images: imgs, generated: (j["usage"] as? [String: Any])?["generated_images"] as? Int)
    }

    // MARK: 实时语音对话（边说边答、可打断）

    /// 实时语音对话的默认模型
    public static let voiceChatModel = "qwen3.8-omni-flash-realtime"

    /// 实时语音对话的连接请求（wss://…/v1/realtime/chat?model=，带 Authorization 头）；宿主自己连时用
    public func voiceChatRequest(model: String? = nil) throws -> URLRequest {
        guard let k = key else { throw KitError.notConnected }
        let model = model ?? self.model(for: .voiceChat) ?? CreaDuckKit.voiceChatModel   // 用户选的 > 中转站推荐 > 默认
        var c = URLComponents(string: base.replacingOccurrences(of: "https://", with: "wss://").replacingOccurrences(of: "http://", with: "ws://") + "/realtime/chat")
        c?.queryItems = [URLQueryItem(name: "model", value: model)]
        guard let u = c?.url else { throw KitError.badURL }
        var req = URLRequest(url: u)
        req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization")
        return req
    }

    /// 开一次实时语音对话。先设好回调，再 `try await chat.waitReady()`，然后不断 `sendAudio`（PCM16 单声道 16 kHz）。
    /// 用完 `await chat.close()` 拿到用量和扣的积分；结束后自动刷新积分。
    public func voiceChat(model: String? = nil, voice: String = "Tina", instructions: String? = nil,
                          tools: [[String: Any]]? = nil, vad: Bool = true) throws -> VoiceChat {
        let req = try voiceChatRequest(model: model)
        var session: [String: Any] = ["modalities": ["text", "audio"], "voice": voice,
                                      "turn_detection": vad ? ["type": "server_vad"] : NSNull()]
        if let instructions { session["instructions"] = instructions }
        if let tools { session["tools"] = tools }
        let chat = VoiceChat(request: req, session: session, vad: vad, urlSession: self.session)
        chat.onFinish = { [weak self] in
            guard let self else { return }
            Task { _ = await self.refreshAccount() }
        }
        chat.onBalanceEmpty = { [weak self] in self?.checkBalance(0) }
        return chat
    }

    /// 一次实时语音对话会话（Qwen-Omni-Realtime，OpenAI Realtime 风格事件，中转站透传）
    public final class VoiceChat: @unchecked Sendable {
        /// 模型说话的声音：PCM16 单声道 24 kHz
        public var onAudio: ((Data) -> Void)? { get { cbLocked { _onAudio } } set { cbLocked { _onAudio = newValue } } }
        private var _onAudio: ((Data) -> Void)?
        /// 用户说的话（text, 是否说完）
        public var onUserText: ((String, Bool) -> Void)? { get { cbLocked { _onUserText } } set { cbLocked { _onUserText = newValue } } }
        private var _onUserText: ((String, Bool) -> Void)?
        /// 模型说的话（字幕）
        public var onText: ((String, Bool) -> Void)? { get { cbLocked { _onText } } set { cbLocked { _onText = newValue } } }
        private var _onText: ((String, Bool) -> Void)?
        /// 用户开口打断：立刻停掉正在播的声音
        public var onInterrupt: (() -> Void)? { get { cbLocked { _onInterrupt } } set { cbLocked { _onInterrupt = newValue } } }
        private var _onInterrupt: (() -> Void)?
        /// 其他所有原始事件（function 工具调用等）
        public var onEvent: (([String: Any]) -> Void)? { get { cbLocked { _onEvent } } set { cbLocked { _onEvent = newValue } } }
        private var _onEvent: (([String: Any]) -> Void)?
        /// 出错（code, message），如 invalid_api_key、upstream_error、event_not_allowed、setting_ignored、network
        public var onError: ((String, String) -> Void)? { get { cbLocked { _onError } } set { cbLocked { _onError = newValue } } }
        private var _onError: ((String, String) -> Void)?

        var onFinish: (() -> Void)? { get { cbLocked { _onFinish } } set { cbLocked { _onFinish = newValue } } }
        private var _onFinish: (() -> Void)?
        var onBalanceEmpty: (() -> Void)? { get { cbLocked { _onBalanceEmpty } } set { cbLocked { _onBalanceEmpty = newValue } } }
        private var _onBalanceEmpty: (() -> Void)?
        private let task: URLSessionWebSocketTask
        private let sessionBody: [String: Any]
        private let vad: Bool
        private let lock = NSLock()
        private let cbLock = NSLock()   // 回调属性：宿主在主线程设，收消息的线程读
        @inline(__always) private func cbLocked<T>(_ f: () throws -> T) rethrows -> T { cbLock.lock(); defer { cbLock.unlock() }; return try f() }
        private var ready = false, closed = false
        private var pending: [[String: Any]] = []
        private var readyWaiters: [CheckedContinuation<Void, Error>] = []
        private var doneWaiters: [CheckedContinuation<(usage: [String: Any]?, credits: Double?), Never>] = []
        private var result: (usage: [String: Any]?, credits: Double?) = (nil, nil)
        /// 回调统一在这条串行队列上按到达顺序调用（后台线程）。创建时先暂停：宿主设好回调、调用 waitReady()
        /// 或开始发送（sendAudio / sendText / send / close）时才放开，在这之前到的消息（如连上就报的错）按顺序补发，不会丢（1.13.0）
        private let deliverQ = DispatchQueue(label: "creaduck.voicechat.callbacks")
        private var released = false
        private func emit(_ f: @escaping () -> Void) { deliverQ.async(execute: f) }
        /// 开始回调（waitReady、发送、close 会自动调用；宿主只想收消息、不发送时可以自己调）
        public func start() {
            lock.lock(); let first = !released; released = true; lock.unlock()
            if first { deliverQ.resume() }
        }

        init(request: URLRequest, session: [String: Any], vad: Bool, urlSession: URLSession) {
            self.sessionBody = session; self.vad = vad
            task = urlSession.webSocketTask(with: request)
            deliverQ.suspend()
            task.resume()
            receive()
        }
        deinit { if !released { deliverQ.resume() } }   // 暂停着的队列不能直接释放

        /// 等到可以开始发声音（收到 session.updated）
        public func waitReady(timeout: TimeInterval = 15) async throws {
            start()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, !self.isReady else { return }
                self.emit { self.onError?("timeout", "实时语音对话连接超时") }
                self.finish()
            }
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                if ready { lock.unlock(); c.resume(); return }
                if closed { lock.unlock(); emit { c.resume(throwing: KitError.server(0, "实时语音对话没有连上")) }; return }   // 排在已到达的 onError 之后
                readyWaiters.append(c); lock.unlock()
            }
        }
        public var isReady: Bool { lock.lock(); defer { lock.unlock() }; return ready }

        /// 发一段麦克风声音：PCM16 单声道 16 kHz
        public func sendAudio(_ pcm: Data) { send(["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()]) }
        /// 手动结束这一句（vad 为 false 时用）
        public func commit() { send(["type": "input_audio_buffer.commit"]); if !vad { send(["type": "response.create"]) } }
        public func clearAudio() { send(["type": "input_audio_buffer.clear"]) }
        /// 发一句文字
        public func sendText(_ text: String) {
            send(["type": "conversation.item.create", "item": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]])
            send(["type": "response.create"])
        }
        /// 停止当前回答
        public func cancel() { send(["type": "response.cancel"]) }

        /// 发原始事件；没准备好之前先排队
        public func send(_ e: [String: Any]) {
            start()
            lock.lock()
            if closed { lock.unlock(); return }
            let t = e["type"] as? String
            if !ready && t != "session.update" && t != "relay.end" { pending.append(e); lock.unlock(); return }
            lock.unlock()
            raw(e)
        }
        private func raw(_ e: [String: Any]) {
            guard let d = try? JSONSerialization.data(withJSONObject: e), let s = String(data: d, encoding: .utf8) else { return }
            task.send(.string(s)) { _ in }
        }

        /// 结束：发 relay.end，等中转站回用量（最多 5 秒）
        @discardableResult
        public func close() async -> (usage: [String: Any]?, credits: Double?) {
            start()
            let (already, res) = lock.withLock { (closed, result) }
            if already { return res }
            raw(["type": "relay.end"])
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in self?.finish() }
            return await withCheckedContinuation { c in
                lock.lock()
                if closed { lock.unlock(); c.resume(returning: result); return }
                doneWaiters.append(c); lock.unlock()
            }
        }

        private func finish() {
            lock.lock()
            if closed { lock.unlock(); return }
            closed = true
            let r = readyWaiters; readyWaiters = []
            let d = doneWaiters; doneWaiters = []
            let res = result; let wasReady = ready
            lock.unlock()
            task.cancel(with: .normalClosure, reason: nil)
            // 排在已到达消息的回调之后：waitReady() 报错前 onError 已经回调；close() 返回时之前的字幕、声音都已经回调完
            emit { [self] in
                if !wasReady { r.forEach { $0.resume(throwing: KitError.server(0, "实时语音对话没有连上")) } }
                d.forEach { $0.resume(returning: res) }
                onFinish?()
            }
        }

        private func receive() {
            task.receive { [weak self] r in
                guard let self else { return }
                switch r {
                case .failure(let e):
                    self.lock.lock(); let c = self.closed; self.lock.unlock()
                    if !c { self.emit { self.onError?("network", e.localizedDescription) } }
                    self.finish()
                case .success(let m):
                    var text: String?
                    switch m { case .string(let s): text = s; case .data(let d): text = String(data: d, encoding: .utf8); @unknown default: break }
                    if let t = text, let d = t.data(using: .utf8), let e = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { self.handle(e) }
                    self.lock.lock(); let c = self.closed; self.lock.unlock()
                    if !c { self.receive() }
                }
            }
        }

        private func handle(_ e: [String: Any]) {
            let type = e["type"] as? String ?? ""
            switch type {
            case "session.created":
                raw(["type": "session.update", "session": sessionBody])
            case "session.updated":
                lock.lock()
                let first = !ready; ready = true
                let p = pending; pending = []
                let w = readyWaiters; readyWaiters = []
                lock.unlock()
                if first { p.forEach(raw); w.forEach { $0.resume() } }
            case "response.audio.delta":
                if let s = e["delta"] as? String, let d = Data(base64Encoded: s) { emit { self.onAudio?(d) } }
            case "response.audio_transcript.delta": let t = e["delta"] as? String ?? ""; emit { self.onText?(t, false) }
            case "response.audio_transcript.done": let t = e["transcript"] as? String ?? ""; emit { self.onText?(t, true) }
            case "conversation.item.input_audio_transcription.delta": let t = e["delta"] as? String ?? ""; emit { self.onUserText?(t, false) }
            case "conversation.item.input_audio_transcription.completed": let t = e["transcript"] as? String ?? ""; emit { self.onUserText?(t, true) }
            case "input_audio_buffer.speech_started": emit { self.onInterrupt?() }
            case "error":
                let err = e["error"] as? [String: Any] ?? [:]
                let code = err["code"] as? String ?? "error", msg = err["message"] as? String ?? ""
                if code == "insufficient_balance" { emit { self.onBalanceEmpty?() } }
                emit { self.onError?(code, msg) }
            case "relay.done":
                lock.lock(); result = (e["usage"] as? [String: Any], e["credits"] as? Double ?? (e["credits"] as? NSNumber)?.doubleValue); lock.unlock()
                finish()
                return
            default: break
            }
            struct Ev: @unchecked Sendable { let e: [String: Any] }
            let ev = Ev(e: e)
            emit { self.onEvent?(ev.e) }
        }
    }

    // MARK: 其他服务商

    /// 拉取其他服务商的模型列表（OpenAI 格式 GET /models；Anthropic 用 /v1/models）
    public func fetchModels(_ e: Endpoint, key: String?) async throws -> [String] {
        var b = e.base.trimmingCharacters(in: .whitespaces); while b.hasSuffix("/") { b.removeLast() }
        var req = try request(b + (e.proto == .anthropic && !b.hasSuffix("/v1") ? "/v1/models" : "/models"), key: e.proto == .openai ? key : nil, timeout: 20)
        req.httpMethod = "GET"; req.setValue(nil, forHTTPHeaderField: "Content-Type")
        if e.proto == .anthropic { req.setValue(key, forHTTPHeaderField: "x-api-key"); req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        let j = try await send(req)
        return ((j["data"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
    }

    /// 内置常见服务商（填 Key 就能用）
    public struct Preset: Codable, Sendable {
        public var id: String
        public var name: String
        public var base: String
        public var proto: Proto
        public var models: [String]
        public var needsKey: Bool
        public var keyURL: String?
    }
    public static let presets: [Preset] = {
        (try? JSONDecoder().decode([Preset].self, from: Data(presetsJSON.utf8))) ?? []
    }()

    // MARK: 推荐（每步最多 3 家，每家最多 3 个选项：便宜 / 均衡 / 质量）

    public enum PickKind: String, Codable, CaseIterable, Sendable {
        case cheap, balanced, quality
        public var label: String { self == .cheap ? "便宜" : self == .balanced ? "均衡" : "质量" }
    }
    public struct Option: Equatable, Sendable { public var kind: PickKind; public var model: Model }
    public struct VendorPick: Equatable, Sendable {
        public var vendor: String
        public var vendorName: String
        public var options: [Option]
    }

    /// 某一步的推荐：先按服务器 rank / 推荐 / 内置偏好排厂商，每家挑便宜、均衡、质量各一个
    public func picks(for s: Solution, vendors: Int = 3, options: Int = 3) -> [VendorPick] {
        Self.picks(catalog[s] ?? [], for: s, vendors: vendors, options: options)
    }

    /// 三个必推（便宜 / 均衡 / 质量，跨厂商，来自服务器 pick）；服务器没标时按名字从全部模型里挑
    public func featured(for s: Solution) -> [Option] {
        let list = catalog[s] ?? []
        if list.contains(where: { $0.pick != nil }) {
            return PickKind.allCases.compactMap { k in list.first { $0.pick == k.rawValue }.map { Option(kind: k, model: $0) } }
        }
        return Self.options(list, max: 3)
    }

    /// 三档推荐（省钱 / 均衡 / 质量）：只读中转站目录里的 pick，和授权页同一套。missing = 目录里这一类一个 pick 都没有（要请中转站补）
    public struct Recommendation: Sendable {
        public var need: Solution
        public var cheap: Model?, balanced: Model?, quality: Model?
        public var models = 0
        public var `default`: Model? { balanced ?? cheap ?? quality }
        /// 规则：至少要有均衡档，缺了算缺口；缺省钱或质量只算提醒（partial）
        public var missing: Bool { balanced == nil }
        public var partial: Bool { balanced != nil && (cheap == nil || quality == nil) }
    }
    /// 只给软件实际用到的 needs；先 try await kit.refresh(needs)
    public func recommendations(for needs: [Solution]) -> [Recommendation] {
        needs.map { n in
            let list = catalog[n] ?? []
            func by(_ k: PickKind) -> Model? { list.first { $0.pick == k.rawValue } }
            return Recommendation(need: n, cheap: by(.cheap), balanced: by(.balanced), quality: by(.quality), models: list.count)
        }
    }

    /// 「推荐」角标在各语言里的写法（短，放得进按钮右上角）
    /// 积分提醒的文字：[标题(低), 说明(低，{0}=剩余积分), 标题(用完), 说明(用完), 去充值, 稍后]
    public static let balanceText: [String: [String]] = [
        "zh-Hans": ["积分低于 5 积分提醒！", "还剩 {0} 积分，充值后继续畅用～", "积分用完啦！", "充值后马上就能继续用", "去充值", "稍后"],
        "zh-Hant": ["積分低於 5 積分提醒！", "還剩 {0} 積分，儲值後繼續暢用～", "積分用完啦！", "儲值後馬上就能繼續用", "去儲值", "稍後"],
        "en": ["Credits below 5!", "{0} credits left. Top up to keep going.", "Out of credits!", "Top up to keep going right away.", "Top up", "Later"],
        "pt": ["Créditos abaixo de 5!", "Restam {0} créditos. Recarregue para continuar.", "Seus créditos acabaram!", "Recarregue para continuar agora mesmo.", "Recarregar", "Depois"],
        "es": ["¡Créditos por debajo de 5!", "Te quedan {0} créditos. Recarga para seguir.", "¡Te quedaste sin créditos!", "Recarga para seguir al instante.", "Recargar", "Luego"],
        "fr": ["Crédits sous la barre des 5 !", "Il reste {0} crédits. Rechargez pour continuer.", "Plus de crédits !", "Rechargez pour continuer tout de suite.", "Recharger", "Plus tard"],
        "de": ["Guthaben unter 5!", "Noch {0} Credits. Jetzt aufladen und weitermachen.", "Guthaben aufgebraucht!", "Aufladen und sofort weitermachen.", "Aufladen", "Später"],
        "it": ["Crediti sotto 5!", "Restano {0} crediti. Ricarica per continuare.", "Crediti esauriti!", "Ricarica per continuare subito.", "Ricarica", "Più tardi"],
        "ja": ["クレジットが5を切りました！", "残り{0}クレジット。チャージして続けよう", "クレジットがなくなりました！", "チャージすればすぐ使えます", "チャージ", "あとで"],
        "ko": ["크레딧이 5 미만이에요!", "{0} 크레딧 남았어요. 충전하고 계속 쓰세요", "크레딧을 다 썼어요!", "충전하면 바로 계속 쓸 수 있어요", "충전", "나중에"],
        "ar": ["رصيدك أقل من 5!", "تبقّى {0} من الرصيد. اشحن لتواصل.", "نفد رصيدك!", "اشحن لتواصل فورًا.", "شحن", "لاحقًا"],
    ]

    /// 界面语言 → 内置文字用的语言键（zh-Hans / zh-Hant / en …）
    public static func langKey(_ lang: String? = nil) -> String {
        let l = lang ?? Locale.preferredLanguages.first ?? "zh-Hans"
        if l.hasPrefix("zh") { return l.contains("Hant") || l.hasSuffix("TW") || l.hasSuffix("HK") || l.hasSuffix("MO") ? "zh-Hant" : "zh-Hans" }
        return String(l.prefix(2))
    }

    public static let recommendLabel: [String: String] = [
        "zh-Hans": "推荐", "zh-Hant": "推薦", "en": "Recommended", "es": "Recomendado", "pt": "Recomendado", "fr": "Recommandé",
        "de": "Empfohlen", "it": "Consigliato", "ja": "おすすめ", "ko": "추천", "ar": "مُوصى به",
    ]
    /// 这一步被中转站推荐的模型（便宜 / 均衡 / 质量三个必推），设置页给它们打角标
    public func recommendedIDs(for s: Solution) -> Set<String> { Set(featured(for: s).map(\.model.id)) }

    static let vendorPreference: [Solution: [String]] = [
        .chat: ["deepseek", "doubao", "qwen", "kimi", "zhipu", "minimax", "openai", "anthropic", "google"],
        .translate: ["deepseek", "qwen", "doubao", "kimi", "openai", "google"],
        .sttFile: ["doubao_speech", "soniox", "deepgram", "qwen"],
        .sttRealtime: ["soniox", "deepgram", "doubao_speech"],
        .omni: ["qwen", "google", "openai"],
        .tts: ["doubao_speech", "deepgram", "minimax"],
    ]

    static func picks(_ list: [Model], for s: Solution, vendors: Int, options: Int) -> [VendorPick] {
        var groups: [(String, String, [Model])] = []
        for m in list {
            if let i = groups.firstIndex(where: { $0.0 == m.vendor }) { groups[i].2.append(m) } else { groups.append((m.vendor, m.vendorName, [m])) }
        }
        let pref = vendorPreference[s] ?? []
        func vscore(_ g: (String, String, [Model])) -> Int {
            if let r = g.2.compactMap(\.rank).min() { return 10_000 - r }
            var v = g.2.contains { $0.recommended } ? 1000 : 0
            if let i = pref.firstIndex(of: g.0) { v += 100 - i }
            return v
        }
        let sorted = groups.enumerated().sorted { a, b in
            let (x, y) = (vscore(a.element), vscore(b.element)); return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
        return sorted.prefix(vendors).map { g in
            VendorPick(vendor: g.0, vendorName: g.1, options: Self.options(g.2, max: options))
        }
    }

    static func kindScore(_ m: Model, _ k: PickKind) -> Int {
        if let p = m.pick { return p == k.rawValue ? 1000 : -1000 }
        let l = m.id.lowercased()
        let cheap = ["economy", "lite", "mini", "nano", "small"].contains { l.contains($0) }
        let fast = ["flash", "turbo", "async", "aura-1"].contains { l.contains($0) }
        let strong = ["pro", "max", "large", "ultra", "plus", "opus", "v6", "multi"].contains { l.contains($0) }
        switch k {
        case .cheap: return (cheap ? 40 : 0) + (fast ? 20 : 0) - (strong ? 30 : 0)
        case .balanced: return (m.recommended ? 100 : 0) + (fast ? 20 : 0) - (cheap ? 10 : 0) - (strong ? 5 : 0)
        case .quality: return (strong ? 40 : 0) - (cheap ? 30 : 0) - (fast ? 20 : 0)
        }
    }

    /// 一家厂商里挑选项：先定均衡，再从剩下的挑质量、便宜；只有一个模型就只给均衡
    static func options(_ models: [Model], max n: Int) -> [Option] {
        func best(_ k: PickKind, _ pool: [Model]) -> Model? {
            pool.enumerated().filter { $0.element.pick == nil || $0.element.pick == k.rawValue }.max { a, b in
                let (x, y) = (kindScore(a.element, k), kindScore(b.element, k)); return x != y ? x < y : a.offset > b.offset
            }?.element
        }
        var pool = models
        var chosen: [PickKind: Model] = [:]
        for k in [PickKind.balanced, .quality, .cheap] where chosen.count < n {
            guard let m = best(k, pool) else { continue }
            chosen[k] = m; pool.removeAll { $0.id == m.id }
        }
        return PickKind.allCases.compactMap { k in chosen[k].map { Option(kind: k, model: $0) } }
    }

    // MARK: 选模型规则（纯函数，测试覆盖）

    static func fits(_ m: Model, _ s: Solution) -> Bool {
        let l = m.id.lowercased()
        if s == .omni && (l.contains("-vl") || l.contains("ocr")) { return false }   // 只看图、不听音频
        let realtime = l.contains("-realtime")
        if s == .omni && realtime { return false }                                    // 实时对话模型归 voiceChat
        if s == .voiceChat { return m.solutions.contains("voiceChat") || realtime }   // 老中转站：solutions 还是 omni，按名字认
        if !m.solutions.isEmpty { return m.solutions.contains(s.rawValue) || (s == .translate && m.solutions.contains("chat")) }
        switch s {
        case .chat, .translate, .omni, .tts, .voiceChat, .image, .video: return true
        case .sttFile: return !(l.contains("realtime") || l.contains("-rt") || l.contains("stream"))
        case .sttRealtime: return !(l.contains("file") || l.contains("async"))
        }
    }

    static func rank(_ list: [Model], for s: Solution) -> [Model] {
        func score(_ m: Model) -> Int {
            let l = m.id.lowercased()
            var v = (m.recommended ? 100 : 0) + (m.pick == "balanced" ? 3000 : m.pick == "cheap" ? 2000 : m.pick == "quality" ? 1000 : 0)   // 默认：均衡，没有就便宜，再没有就质量
            switch s {
            case .translate: if l.contains("flash") || l.contains("turbo") || l.contains("lite") { v += 20 }; if l.contains("pro") { v -= 10 }
            case .sttFile: if l.contains("file") { v += 20 } else if l.contains("async") { v += 15 }   // 同步文件识别比异步排队快
            case .sttRealtime: if l.contains("realtime") || l.contains("-rt") || l.contains("stream") || l.contains("nova") { v += 20 }
            default: break
            }
            return v
        }
        return list.enumerated().sorted { (a, b) in
            let (x, y) = (score(a.element), score(b.element)); return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    }

    static func isDeepSeek(_ model: String) -> Bool { model.lowercased().contains("deepseek") }

    // MARK: HTTP

    private func models(type: String, key: String) async throws -> [Model] {
        let j = try await get(base + "/models?type=\(type)", key: key)
        return ((j["data"] as? [[String: Any]]) ?? []).compactMap { m in
            guard let id = m["id"] as? String else { return nil }
            if let t = m["type"] as? String, t != type { return nil }
            return Model(id: id, type: type, vendor: (m["vendor"] as? String) ?? "other",
                         vendorName: (m["vendor_name"] as? String) ?? ((m["vendor"] as? String) ?? "其他"),
                         description: (m["description"] as? String) ?? "", recommended: (m["recommended"] as? Bool) ?? false,
                         solutions: (m["solutions"] as? [String]) ?? [],
                         voices: ((m["voices"] as? [Any]) ?? []).compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["id"] as? String) },
                         defaultVoice: m["default_voice"] as? String,
                         ranks: (m["rank"] as? [String: Int]) ?? ((m["rank"] as? Int).map { ["*": $0] } ?? [:]),
                         picks: (m["pick"] as? [String: String]) ?? ((m["pick"] as? String).map { ["*": $0] } ?? [:]))
        }
    }

    private func post(_ url: String, json: [String: Any], key: String? = nil, timeout: TimeInterval = 20) async throws -> [String: Any] {
        guard let u = URL(string: url) else { throw KitError.badURL }
        var req = URLRequest(url: u, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: json)
        return try await send(req)
    }

    private func request(_ url: String, key: String?, timeout: TimeInterval) throws -> URLRequest {
        guard let u = URL(string: url) else { throw KitError.badURL }
        var req = URLRequest(url: u, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return req
    }

    private func get(_ url: String, key: String) async throws -> [String: Any] {
        guard let u = URL(string: url) else { throw KitError.badURL }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return try await send(req)
    }

    private func send(_ req: URLRequest) async throws -> [String: Any] {
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 402, req.url?.absoluteString.hasPrefix(base) == true { checkBalance(0) }   // 中转站说积分不够
        guard (200..<300).contains(code) else { throw Self.error(code, data) }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    static func error(_ code: Int, _ data: Data) -> KitError {
        let j = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let m = (j["detail"] as? String) ?? ((j["error"] as? [String: Any])?["message"] as? String)
            ?? String(data: data.prefix(200), encoding: .utf8) ?? ""
        return .server(code, m)
    }

    static func message(_ j: [String: Any]) throws -> String {
        var out = (((j["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String) ?? ""
        if let r = out.range(of: "</think>") { out = String(out[r.upperBound...]) }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.isEmpty { throw KitError.empty }
        return out
    }

    private func num(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) ?? (v as? String).flatMap(Double.init) }
}

// <presets>（由 tools/embed-presets.py 从 presets.json 生成，勿手改）
let presetsJSON = #"""
[{"id": "deepseek", "name": "DeepSeek", "base": "https://api.deepseek.com", "proto": "openai", "models": ["deepseek-flash", "deepseek-v4-pro"], "needsKey": true, "keyURL": "https://platform.deepseek.com/api_keys"}, {"id": "openai", "name": "OpenAI", "base": "https://api.openai.com/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://platform.openai.com/api-keys"}, {"id": "anthropic", "name": "Anthropic (Claude)", "base": "https://api.anthropic.com", "proto": "anthropic", "models": [], "needsKey": true, "keyURL": "https://console.anthropic.com/settings/keys"}, {"id": "google", "name": "Google Gemini", "base": "https://generativelanguage.googleapis.com/v1beta/openai", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://aistudio.google.com/apikey"}, {"id": "openrouter", "name": "OpenRouter", "base": "https://openrouter.ai/api/v1", "proto": "openai", "models": ["openrouter/free"], "needsKey": true, "keyURL": "https://openrouter.ai/keys"}, {"id": "moonshot", "name": "Kimi（月之暗面）", "base": "https://api.moonshot.cn/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://platform.moonshot.cn/console/api-keys"}, {"id": "moonshot-intl", "name": "Kimi (Moonshot AI, international)", "base": "https://api.moonshot.ai/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://platform.moonshot.ai/console/api-keys"}, {"id": "qwen", "name": "通义千问（阿里云百炼）", "base": "https://dashscope.aliyuncs.com/compatible-mode/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://bailian.console.aliyun.com/"}, {"id": "qwen-intl", "name": "Qwen (Alibaba Cloud, international)", "base": "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": null}, {"id": "doubao", "name": "豆包（火山方舟）", "base": "https://ark.cn-beijing.volces.com/api/v3", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://console.volcengine.com/ark"}, {"id": "zhipu", "name": "智谱 GLM", "base": "https://open.bigmodel.cn/api/paas/v4", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://open.bigmodel.cn/usercenter/apikeys"}, {"id": "minimax", "name": "MiniMax", "base": "https://api.minimaxi.com/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": null}, {"id": "siliconflow", "name": "硅基流动 SiliconFlow", "base": "https://api.siliconflow.cn/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://cloud.siliconflow.cn/account/ak"}, {"id": "groq", "name": "Groq", "base": "https://api.groq.com/openai/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://console.groq.com/keys"}, {"id": "mistral", "name": "Mistral", "base": "https://api.mistral.ai/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://console.mistral.ai/api-keys"}, {"id": "xai", "name": "xAI (Grok)", "base": "https://api.x.ai/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": "https://console.x.ai/"}, {"id": "together", "name": "Together AI", "base": "https://api.together.xyz/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": null}, {"id": "fireworks", "name": "Fireworks", "base": "https://api.fireworks.ai/inference/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": null}, {"id": "cerebras", "name": "Cerebras", "base": "https://api.cerebras.ai/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": null}, {"id": "nvidia", "name": "NVIDIA NIM", "base": "https://integrate.api.nvidia.com/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": null}, {"id": "huggingface", "name": "Hugging Face", "base": "https://router.huggingface.co/v1", "proto": "openai", "models": [], "needsKey": true, "keyURL": null}, {"id": "ollama", "name": "Ollama（本机）", "base": "http://localhost:11434/v1", "proto": "openai", "models": [], "needsKey": false, "keyURL": null}, {"id": "lmstudio", "name": "LM Studio（本机）", "base": "http://localhost:1234/v1", "proto": "openai", "models": [], "needsKey": false, "keyURL": null}]
"""#
// </presets>
