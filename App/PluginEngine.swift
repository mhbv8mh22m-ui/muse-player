import CommonCrypto
import CryptoKit
import Foundation
@preconcurrency import JavaScriptCore

enum PluginError: LocalizedError {
    case scriptFetch(String)
    case unsupportedAsset(String)
    case missingFunction(String, String)
    case jsException(String, String)
    case timeout(String)
    case unsupportedKind(SiteKind, String)

    var errorDescription: String? {
        switch self {
        case .scriptFetch(let message):
            return "插件脚本加载失败：\(message)"
        case .unsupportedAsset(let name):
            return "插件依赖了应用内资源「\(name)」，Muse One 暂未内置该库"
        case .missingFunction(let site, let function):
            return "插件源「\(site)」没有实现 \(function)()"
        case .jsException(let site, let message):
            return "插件源「\(site)」运行出错：\(message)"
        case .timeout(let site):
            return "插件源「\(site)」响应超时"
        case .unsupportedKind(let kind, let site):
            switch kind {
            case .jarPlugin:
                return "「\(site)」是 JAR（Android DEX）插件，iOS 上需要 DEX 运行时，暂不支持"
            case .pythonPlugin:
                return "「\(site)」是 Python 插件，需要内嵌 CPython，暂不支持"
            default:
                return "「\(site)」的来源类型暂不支持"
            }
        }
    }
}

/// JavaScript spider runtime for TVBox `type: 3` sites whose `api` is a
/// `.js` file. Two shapes are supported:
///
/// 1. Standalone T3 spiders exporting { init, home, homeVod, category,
///    detail, search, play } (via `export default`, `__jsEvalReturn()`,
///    or plain global functions), including drpy engine scripts
///    (api = drpy2.min.js, ext = rule file) when their imports resolve.
/// 2. A fallback drpy rule interpreter: if the engine script cannot run
///    (e.g. it imports app-bundled assets), the rule file from `ext` is
///    evaluated on its own and common rule fields are interpreted
///    natively (see DrpyRule.swift).
///
/// Host bridges mirror the CatVod/TVBox JS environment: synchronous
/// `req`, `local` storage, `pdfh/pdfa/pd` HTML selectors, `md5X`,
/// base64, `aesX`, `joinUrl`, timers and console logging. Each site
/// gets its own JSContext on its own serial queue (max 6 cached).
enum PluginEngine {

    // MARK: Public API

    /// Call a spider function and return its result as a JSON string
    /// (spiders may return either a JSON string or an object).
    static func call(site: Site, function: String, args: [Any]) async throws -> String {
        guard site.isJSPlugin else {
            throw PluginError.unsupportedKind(site.kind, site.name)
        }
        let session = session(for: site)
        do {
            try await session.prepare()
            return try await session.call(function: function, args: args)
        } catch let error as PluginError {
            if case .timeout = error { evict(site) }
            throw error
        }
    }

    // MARK: Session cache

    private static let cacheLock = NSLock()
    private static var sessions: [String: SpiderSession] = [:]
    private static var sessionOrder: [String] = []
    private static var scriptCache: [String: String] = [:]

    private static func cacheKey(_ site: Site) -> String {
        site.key + "|" + site.api + "|" + (site.ext ?? "")
    }

    private static func session(for site: Site) -> SpiderSession {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let key = cacheKey(site)
        if let existing = sessions[key] { return existing }
        let session = SpiderSession(site: site)
        sessions[key] = session
        sessionOrder.append(key)
        while sessionOrder.count > 6 {
            let oldest = sessionOrder.removeFirst()
            sessions.removeValue(forKey: oldest)
        }
        return session
    }

    private static func evict(_ site: Site) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let key = cacheKey(site)
        sessions.removeValue(forKey: key)
        sessionOrder.removeAll { $0 == key }
    }

    /// Drop in-memory spider sessions and fetched scripts (Settings → 清除缓存).
    static func clearCaches() {
        cacheLock.lock()
        sessions.removeAll()
        sessionOrder.removeAll()
        scriptCache.removeAll()
        cacheLock.unlock()
    }

    static func fetchScript(_ urlString: String) async throws -> String {
        cacheLock.lock()
        let cached = scriptCache[urlString]
        cacheLock.unlock()
        if let cached { return cached }
        let text = try await APIClient.fetchText(urlString)
        cacheLock.lock()
        // 脚本缓存封顶：最多 24 份、单份超 2MB 不常驻，防内存涨。
        if text.utf8.count <= 2 * 1024 * 1024 {
            if scriptCache.count >= 24 { scriptCache.removeAll() }
            scriptCache[urlString] = text
        }
        cacheLock.unlock()
        return text
    }
}

// MARK: - One spider instance

final class SpiderSession {
    let site: Site
    private let queue = DispatchQueue(label: "muse.spider")
    private var context: JSContext?
    private var spider: JSValue?
    private var drpyRule: DrpyRule?
    private var prepared = false
    private var lastException: String?

    init(site: Site) { self.site = site }

    // MARK: Loading

    func prepare() async throws {
        if prepared { return }

        let rawScript: String
        if site.api == "muse://sample-spider" {
            rawScript = SampleSpider.source
        } else {
            do {
                rawScript = try await PluginEngine.fetchScript(site.api)
            } catch {
                // Engine unreachable but ext may be a drpy rule we can run.
                if try await prepareDrpyFallback() { prepared = true; return }
                throw PluginError.scriptFetch(error.localizedDescription)
            }
        }

        do {
            let script = try await ModuleTransform.transform(
                rawScript, baseURL: site.api, depth: 0
            )
            try await evaluateAndInit(script: script)
            prepared = true
        } catch {
            if try await prepareDrpyFallback() {
                prepared = true
                return
            }
            throw error
        }
    }

    private func evaluateAndInit(script: String) async throws {
        let ctx = makeContext()
        context = ctx

        try await runOnQueue {
            self.lastException = nil
            ctx.evaluateScript(script, withSourceURL: URL(string: self.site.api))
            if let message = self.lastException {
                throw PluginError.jsException(self.site.name, message)
            }
            self.spider = self.findSpider(in: ctx)
            if self.spider == nil {
                // The script itself may be a drpy rule (var rule = {...}).
                if let rule = self.extractRule(from: ctx) {
                    self.drpyRule = DrpyRule(rule: rule, session: self)
                    return
                }
                throw PluginError.jsException(
                    self.site.name, "脚本没有导出 spider 对象"
                )
            }
        }

        if drpyRule == nil, let spider,
           spider.hasProperty("init"),
           spider.objectForKeyedSubscript("init").isObject {
            _ = try await call(function: "init", args: [site.ext ?? ""])
        }
    }

    /// ext points at a drpy rule file (or contains the rule text):
    /// evaluate it alone and interpret the rule natively.
    private func prepareDrpyFallback() async throws -> Bool {
        guard let ext = site.ext, !ext.isEmpty else { return false }
        let ruleText: String
        if ext.hasPrefix("http") {
            guard ext.lowercased().contains(".js") else { return false }
            ruleText = (try? await PluginEngine.fetchScript(ext)) ?? ""
        } else if ext.contains("rule") {
            ruleText = ext
        } else {
            return false
        }
        guard ruleText.contains("rule") else { return false }

        let script = try await ModuleTransform.transform(
            ruleText, baseURL: ext.hasPrefix("http") ? ext : site.api, depth: 0
        )
        let ctx = makeContext()
        context = ctx
        spider = nil
        let extracted: [String: Any]? = try await runOnQueue {
            self.lastException = nil
            ctx.evaluateScript(script)
            return self.extractRule(from: ctx)
        }
        guard let extracted else { return false }
        drpyRule = DrpyRule(rule: extracted, session: self)
        return true
    }

    private func findSpider(in ctx: JSContext) -> JSValue? {
        if let value = ctx.objectForKeyedSubscript("__spider_default"),
           value.isObject, value.hasProperty("home") || value.hasProperty("category") {
            return value
        }
        if let factory = ctx.objectForKeyedSubscript("__jsEvalReturn"),
           factory.isObject {
            lastException = nil
            let value = factory.call(withArguments: [])
            if lastException == nil, let value, value.isObject {
                return value
            }
        }
        // Plain global functions.
        let probe = ctx.evaluateScript("""
        (function () {
          var s = {};
          ['init','home','homeVod','category','detail','search','play']
            .forEach(function (n) {
              if (typeof globalThis[n] === 'function') s[n] = globalThis[n];
            });
          return s;
        })()
        """)
        if let probe, probe.isObject,
           probe.hasProperty("home") || probe.hasProperty("category") {
            return probe
        }
        return nil
    }

    private func extractRule(from ctx: JSContext) -> [String: Any]? {
        guard let json = ctx.evaluateScript(
            "typeof rule !== 'undefined' ? JSON.stringify(rule) : ''"
        )?.toString(), !json.isEmpty,
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            return nil
        }
        return dict
    }

    // MARK: Calling

    func call(function: String, args: [Any]) async throws -> String {
        if let drpyRule {
            return try await drpyRule.handle(function: function, args: args, site: site)
        }
        guard let spider else {
            throw PluginError.jsException(site.name, "插件尚未初始化")
        }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try self.callBlocking(
                        spider: spider, function: function, args: args
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func callBlocking(
        spider: JSValue, function: String, args: [Any]
    ) throws -> String {
        var promise: JSValue?
        var immediate: JSValue?

        try runOnQueueSync {
            guard spider.hasProperty(function),
                  let fn = spider.objectForKeyedSubscript(function),
                  fn.isObject else {
                throw PluginError.missingFunction(self.site.name, function)
            }
            self.lastException = nil
            let result = fn.call(withArguments: args)
            if let message = self.lastException {
                throw PluginError.jsException(self.site.name, message)
            }
            guard let result, !result.isUndefined, !result.isNull else {
                immediate = nil
                return
            }
            if result.isObject,
               let then = result.objectForKeyedSubscript("then"),
               then.isObject {
                promise = result
            } else {
                immediate = result
            }
        }

        if let immediate {
            return Self.jsonString(from: immediate)
        }
        guard let promise else { return "" }

        // Await the promise (async spider functions).
        let semaphore = DispatchSemaphore(value: 0)
        var resolved: JSValue?
        var rejected: String?
        let onResolve: @convention(block) (JSValue) -> Void = { value in
            resolved = value
            semaphore.signal()
        }
        let onReject: @convention(block) (JSValue) -> Void = { value in
            rejected = value.toString() ?? "Promise rejected"
            semaphore.signal()
        }
        runOnQueueSync {
            promise.objectForKeyedSubscript("then")?
                .call(withArguments: [onResolve, onReject])
        }
        if semaphore.wait(timeout: .now() + 30) == .timedOut {
            throw PluginError.timeout(site.name)
        }
        if let rejected {
            throw PluginError.jsException(site.name, rejected)
        }
        guard let resolved, !resolved.isUndefined, !resolved.isNull else {
            return ""
        }
        return Self.jsonString(from: resolved)
    }

    static func jsonString(from value: JSValue) -> String {
        if value.isString { return value.toString() ?? "" }
        if let dict = value.toDictionary(),
           let data = try? JSONSerialization.data(withJSONObject: dict) {
            return String(data: data, encoding: .utf8) ?? ""
        }
        if let array = value.toArray(),
           let data = try? JSONSerialization.data(withJSONObject: array) {
            return String(data: data, encoding: .utf8) ?? ""
        }
        return value.toString() ?? ""
    }

    /// Evaluate a drpy `js:` snippet with `input` bound; returns the
    /// (possibly reassigned) input, plus VODS/d globals as JSON.
    func evaluateSnippet(
        _ code: String, input: String
    ) throws -> (input: String, vodsJSON: String) {
        guard let context else { return (input, "") }
        return try runOnQueueSync {
            context.setObject(input, forKeyedSubscript: "input" as NSString)
            context.evaluateScript("var VODS = []; var d = [];")
            self.lastException = nil
            context.evaluateScript(code)
            if let message = self.lastException {
                throw PluginError.jsException(self.site.name, message)
            }
            let newInput = context.objectForKeyedSubscript("input")?.toString() ?? input
            let vods = context.evaluateScript(
                "JSON.stringify((typeof VODS !== 'undefined' && VODS.length) ? VODS : d)"
            )?.toString() ?? ""
            return (newInput, vods)
        }
    }

    // MARK: Queue helpers

    private func runOnQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try work()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    @discardableResult
    func runOnQueueSync<T>(_ work: () throws -> T) rethrows -> T {
        try queue.sync(execute: work)
    }

    // MARK: JSContext + host bridges

    private func makeContext() -> JSContext {
        let ctx = JSContext()!
        ctx.exceptionHandler = { [weak self] _, exception in
            self?.lastException = exception?.toString()
        }
        HostBridge.install(into: ctx, session: self)
        ctx.evaluateScript(HostBridge.prelude)
        return ctx
    }

    func scheduleTimer(id: String, milliseconds: Double) {
        queue.asyncAfter(deadline: .now() + milliseconds / 1000) { [weak self] in
            self?.context?.evaluateScript(
                "if (globalThis.__timers && __timers['\(id)']) { var f = __timers['\(id)']; delete __timers['\(id)']; f(); }"
            )
        }
    }
}

// MARK: - Host bridges (CatVod JS environment)

enum HostBridge {
    static func install(into ctx: JSContext, session: SpiderSession) {
        let siteKey = session.site.key

        let reqBlock: @convention(block) (String, JSValue) -> NSDictionary = {
            url, options in
            SynchronousHTTP.request(url: url, options: options)
        }
        ctx.setObject(reqBlock, forKeyedSubscript: "req" as NSString)
        ctx.setObject(reqBlock, forKeyedSubscript: "http" as NSString)

        let pdfhBlock: @convention(block) (String, String) -> String = { html, rule in
            HTMLSelector.pdfh(html: html, rule: rule)
        }
        ctx.setObject(pdfhBlock, forKeyedSubscript: "__pdfh" as NSString)

        let pdfaBlock: @convention(block) (String, String) -> NSArray = { html, selector in
            HTMLSelector.pdfa(html: html, selector: selector) as NSArray
        }
        ctx.setObject(pdfaBlock, forKeyedSubscript: "__pdfa" as NSString)

        let pdBlock: @convention(block) (String, String, String) -> String = {
            html, rule, base in
            HTMLSelector.pd(html: html, rule: rule, baseURL: base)
        }
        ctx.setObject(pdBlock, forKeyedSubscript: "__pd" as NSString)

        let md5Block: @convention(block) (String) -> String = { text in
            Insecure.MD5.hash(data: Data(text.utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        ctx.setObject(md5Block, forKeyedSubscript: "__md5" as NSString)

        let shaBlock: @convention(block) (String) -> String = { text in
            SHA256.hash(data: Data(text.utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        ctx.setObject(shaBlock, forKeyedSubscript: "__sha256" as NSString)

        let aesBlock: @convention(block) (String, Bool, String, String, String) -> String = {
            mode, encrypt, input, key, iv in
            AESHelper.crypt(mode: mode, encrypt: encrypt, input: input, key: key, iv: iv)
        }
        ctx.setObject(aesBlock, forKeyedSubscript: "__aes" as NSString)

        let localGet: @convention(block) (String) -> String = { key in
            UserDefaults.standard.string(forKey: "spider.\(siteKey).\(key)") ?? ""
        }
        ctx.setObject(localGet, forKeyedSubscript: "__localGet" as NSString)

        let localSet: @convention(block) (String, String) -> Void = { key, value in
            UserDefaults.standard.set(value, forKey: "spider.\(siteKey).\(key)")
        }
        ctx.setObject(localSet, forKeyedSubscript: "__localSet" as NSString)

        let localDelete: @convention(block) (String) -> Void = { key in
            UserDefaults.standard.removeObject(forKey: "spider.\(siteKey).\(key)")
        }
        ctx.setObject(localDelete, forKeyedSubscript: "__localDelete" as NSString)

        let b64Encode: @convention(block) (String) -> String = { text in
            let bytes = text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
            return Data(bytes).base64EncodedString()
        }
        ctx.setObject(b64Encode, forKeyedSubscript: "__b64encode" as NSString)

        let b64Decode: @convention(block) (String) -> String = { text in
            guard let data = Data(base64Encoded: text) else { return "" }
            return String(data.map { Character(UnicodeScalar($0)) })
        }
        ctx.setObject(b64Decode, forKeyedSubscript: "__b64decode" as NSString)

        let logBlock: @convention(block) (String) -> Void = { message in
            print("[spider:\(siteKey)] \(message)")
        }
        ctx.setObject(logBlock, forKeyedSubscript: "__log" as NSString)

        let timerBlock: @convention(block) (String, Double) -> Void = {
            [weak session] id, milliseconds in
            session?.scheduleTimer(id: id, milliseconds: milliseconds)
        }
        ctx.setObject(timerBlock, forKeyedSubscript: "__hostSetTimeout" as NSString)
    }

    static let prelude = """
    var globalThis = this;
    var console = { log: function () {
      __log(Array.prototype.map.call(arguments, function (a) {
        return typeof a === 'object' ? JSON.stringify(a) : String(a);
      }).join(' '));
    }};
    console.info = console.log; console.warn = console.log; console.error = console.log;
    var log = console.log;
    var print = console.log;

    function btoa(text) { return __b64encode(String(text)); }
    function atob(text) { return __b64decode(String(text)); }

    // Promise-shaped fetch over the synchronous req bridge.
    function fetch(url, options) {
      var r = req(String(url), options || {});
      return Promise.resolve({
        ok: r.code >= 200 && r.code < 300,
        status: r.code,
        headers: { get: function (k) {
          return r.headers[String(k).toLowerCase()] || null;
        }},
        text: function () { return Promise.resolve(r.content); },
        json: function () { return Promise.resolve(JSON.parse(r.content)); }
      });
    }

    function TextEncoder() {}
    TextEncoder.prototype.encode = function (text) {
      var utf8 = unescape(encodeURIComponent(String(text)));
      var bytes = new Uint8Array(utf8.length);
      for (var i = 0; i < utf8.length; i++) bytes[i] = utf8.charCodeAt(i);
      return bytes;
    };
    function TextDecoder() {}
    TextDecoder.prototype.decode = function (bytes) {
      var binary = '';
      var view = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
      for (var i = 0; i < view.length; i++) {
        binary += String.fromCharCode(view[i]);
      }
      return decodeURIComponent(escape(binary));
    };

    var local = {
      get: function (k) { return __localGet(k); },
      set: function (k, v) { __localSet(k, String(v)); },
      delete: function (k) { __localDelete(k); },
      getItem: function (k) { return __localGet(k); },
      setItem: function (k, v) { __localSet(k, String(v)); },
      removeItem: function (k) { __localDelete(k); }
    };

    function md5X(text) { return __md5(String(text)); }
    function sha256X(text) { return __sha256(String(text)); }
    function base64Encode(text) {
      return btoa(unescape(encodeURIComponent(String(text))));
    }
    function base64Decode(text) {
      return decodeURIComponent(escape(atob(String(text))));
    }
    function aesX(mode, encrypt, input, key, iv) {
      return __aes(String(mode || ''), !!encrypt, String(input || ''),
                   String(key || ''), String(iv || ''));
    }
    function rsaX() { return ''; }
    function joinUrl(base, rel) {
      if (!rel) return base || '';
      if (/^https?:\\/\\//.test(rel)) return rel;
      if (rel.indexOf('//') === 0) return 'https:' + rel;
      if (!base) return rel;
      var m = String(base).match(/^(https?:\\/\\/[^\\/]+)(.*)$/);
      if (!m) return rel;
      if (rel.charAt(0) === '/') return m[1] + rel;
      var dir = (m[2] || '/').replace(/[^\\/]*$/, '');
      return m[1] + dir + rel;
    }
    function getProxy() { return ''; }
    function js2Proxy() { return ''; }

    var MY_URL = '';
    function pdfh(html, rule) { return __pdfh(String(html || ''), String(rule || '')); }
    function pdfa(html, selector) { return __pdfa(String(html || ''), String(selector || '')); }
    function pd(html, rule, base) {
      return __pd(String(html || ''), String(rule || ''), String(base || MY_URL || ''));
    }

    var __timers = {};
    var __timerSeq = 0;
    function setTimeout(fn, ms) {
      var id = 't' + (++__timerSeq);
      __timers[id] = fn;
      __hostSetTimeout(id, ms || 0);
      return id;
    }
    function clearTimeout(id) { delete __timers[id]; }

    // Minimal CryptoJS surface some spiders touch directly.
    var __cryptoStub = {
      MD5: function (t) { return { toString: function () { return __md5(String(t)); } }; },
      SHA256: function (t) { return { toString: function () { return __sha256(String(t)); } }; },
      enc: { Utf8: { parse: function (t) { return String(t); },
                     stringify: function (t) { return String(t); } } }
    };
    // Minimal cheerio surface backed by pdfh/pdfa.
    var __cheerioStub = {
      load: function (html) {
        return function (selector) {
          var els = selector ? pdfa(html, selector) : [html];
          return {
            length: els.length,
            text: function () { return els.map(function (e) { return pdfh(e, '&&Text'); }).join(''); },
            html: function () { return els.length ? pdfh(els[0], '&&Html') : ''; },
            attr: function (name) { return els.length ? pdfh(els[0], '&&' + name) : ''; },
            each: function (cb) { els.forEach(function (e, i) { cb(i, e); }); },
            eq: function (i) { return __cheerioStub.load(els[i] || '')(); },
            first: function () { return __cheerioStub.load(els[0] || '')(); }
          };
        };
      }
    };
    """
}

// MARK: - Synchronous HTTP for req()

enum SynchronousHTTP {
    static func request(url: String, options: JSValue) -> NSDictionary {
        guard let target = URL(string: url) else {
            return ["content": "", "code": 0, "headers": [:]]
        }
        var request = URLRequest(url: target)
        request.timeoutInterval = 20
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        var bufferMode = 0
        if options.isObject, let dict = options.toDictionary() {
            if let method = dict["method"] as? String {
                request.httpMethod = method.uppercased()
            }
            if let headers = dict["headers"] as? [String: Any] {
                for (key, value) in headers {
                    request.setValue(String(describing: value), forHTTPHeaderField: key)
                }
            }
            if let timeout = (dict["timeout"] as? NSNumber)?.doubleValue, timeout > 0 {
                request.timeoutInterval = timeout > 1000 ? timeout / 1000 : timeout
            }
            if let buffer = (dict["buffer"] as? NSNumber)?.intValue {
                bufferMode = buffer
            }
            let body = dict["data"] ?? dict["body"]
            if let bodyString = body as? String {
                request.httpBody = Data(bodyString.utf8)
                if request.httpMethod == nil || request.httpMethod == "GET" {
                    request.httpMethod = "POST"
                }
            } else if let bodyDict = body as? [String: Any] {
                let contentType = request.value(forHTTPHeaderField: "Content-Type") ?? ""
                if contentType.contains("json") {
                    request.httpBody = try? JSONSerialization.data(withJSONObject: bodyDict)
                } else {
                    let form = bodyDict.map { key, value in
                        "\(key)=\(String(describing: value).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")"
                    }.joined(separator: "&")
                    request.httpBody = Data(form.utf8)
                    if contentType.isEmpty {
                        request.setValue(
                            "application/x-www-form-urlencoded",
                            forHTTPHeaderField: "Content-Type"
                        )
                    }
                }
                if request.httpMethod == nil || request.httpMethod == "GET" {
                    request.httpMethod = "POST"
                }
            }
        }

        let semaphore = DispatchSemaphore(value: 0)
        var result: NSDictionary = ["content": "", "code": 0, "headers": [:]]
        let task = SharedHTTP.session.dataTask(with: request) { data, response, _ in
            var headers: [String: String] = [:]
            var code = 0
            if let http = response as? HTTPURLResponse {
                code = http.statusCode
                for (key, value) in http.allHeaderFields {
                    headers[String(describing: key).lowercased()] =
                        String(describing: value)
                }
            }
            let content: String
            if let data {
                content = bufferMode > 0
                    ? data.base64EncodedString()
                    : (String(data: data, encoding: .utf8)
                        ?? String(data: data, encoding: .gb18030) ?? "")
            } else {
                content = ""
            }
            result = ["content": content, "code": code, "headers": headers]
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + request.timeoutInterval + 5) == .timedOut {
            task.cancel()
        }
        return result
    }
}

// MARK: - AES (aesX bridge)

enum AESHelper {
    /// CatVod aesX(mode, encrypt, input, key, iv): mode like
    /// "AES/CBC/PKCS5Padding" or "AES/ECB/PKCS7Padding". Encrypt takes
    /// plaintext and returns base64; decrypt takes base64, returns text.
    static func crypt(
        mode: String, encrypt: Bool, input: String, key: String, iv: String
    ) -> String {
        let useECB = mode.uppercased().contains("ECB")
        let keyData = Data(key.utf8)
        guard [16, 24, 32].contains(keyData.count) else { return "" }
        let inputData = encrypt
            ? Data(input.utf8)
            : (Data(base64Encoded: input) ?? Data())
        guard !inputData.isEmpty else { return "" }

        let ivBytes = [UInt8](iv.utf8)
        var outLength = 0
        var outBytes = [UInt8](repeating: 0, count: inputData.count + kCCBlockSizeAES128)
        let status = CCCrypt(
            CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionPKCS7Padding | (useECB ? kCCOptionECBMode : 0)),
            [UInt8](keyData), keyData.count,
            useECB ? nil : ivBytes,
            [UInt8](inputData), inputData.count,
            &outBytes, outBytes.count,
            &outLength
        )
        guard status == kCCSuccess else { return "" }
        let out = Data(outBytes.prefix(outLength))
        return encrypt
            ? out.base64EncodedString()
            : (String(data: out, encoding: .utf8) ?? "")
    }
}

// MARK: - ES module shim

enum ModuleTransform {
    /// Best-effort ES module -> plain script conversion:
    /// - http(s)/relative imports are fetched and inlined (depth-limited)
    /// - assets:// imports of cheerio/crypto-js map to host stubs;
    ///   other bundled assets fail loudly
    /// - `export default` becomes globalThis.__spider_default
    /// - other export keywords are stripped
    static func transform(
        _ script: String, baseURL: String, depth: Int
    ) async throws -> String {
        var prelude = ""
        var lines: [String] = []

        for line in script.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("import ") || trimmed.hasPrefix("import'") 
                    || trimmed.hasPrefix("import\"") else {
                lines.append(line)
                continue
            }
            guard let specifier = importSpecifier(trimmed) else {
                lines.append(line)
                continue
            }
            let binding = importBinding(trimmed)

            if specifier.hasPrefix("assets://") {
                let lower = specifier.lowercased()
                if lower.contains("cheerio") || lower.contains("cat.js") {
                    if let binding {
                        prelude += "var \(binding) = __cheerioStub;\n"
                    }
                } else if lower.contains("crypto") {
                    prelude += "var CryptoJS = __cryptoStub;\n"
                    if let binding, binding != "CryptoJS" {
                        prelude += "var \(binding) = __cryptoStub;\n"
                    }
                } else {
                    throw PluginError.unsupportedAsset(specifier)
                }
                continue
            }

            guard depth < 3 else { continue }
            let resolved = resolve(specifier, against: baseURL)
            let imported = try await PluginEngine.fetchScript(resolved)
            let transformed = try await transform(
                imported, baseURL: resolved, depth: depth + 1
            )
            prelude += transformed + "\n"
            if let binding {
                prelude += """
                var \(binding) = (typeof globalThis['\(binding)'] !== 'undefined')
                  ? globalThis['\(binding)'] : globalThis.__spider_default;
                """
            }
        }

        var body = lines.joined(separator: "\n")
        body = body.replacingOccurrences(
            of: "export default", with: "globalThis.__spider_default ="
        )
        body = body.replacingOccurrences(
            of: #"(?m)^export\s+(async\s+function|function|const|let|var|class)\s"#,
            with: "$1 ", options: .regularExpression
        )
        body = body.replacingOccurrences(
            of: #"(?m)^export\s*\{[^}]*\};?\s*$"#,
            with: "", options: .regularExpression
        )
        return prelude + "\n" + body
    }

    private static func importSpecifier(_ line: String) -> String? {
        for quote in ["'", "\""] {
            let parts = line.components(separatedBy: quote)
            if parts.count >= 3 { return parts[1] }
        }
        return nil
    }

    private static func importBinding(_ line: String) -> String? {
        // import Name from '...' / import * as Name from '...'
        let cleaned = line
            .replacingOccurrences(of: "import", with: "")
            .trimmingCharacters(in: .whitespaces)
        if cleaned.hasPrefix("*") {
            let parts = cleaned.components(separatedBy: " ")
                .filter { !$0.isEmpty }
            if parts.count >= 3, parts[1] == "as" { return parts[2] }
            return nil
        }
        if cleaned.hasPrefix("{") { return nil } // named imports: inlined globals
        let name = cleaned.split(separator: " ").first.map(String.init) ?? ""
        return name.isEmpty || name.hasPrefix("'") || name.hasPrefix("\"")
            ? nil : name
    }

    private static func resolve(_ specifier: String, against base: String) -> String {
        if specifier.hasPrefix("http") { return specifier }
        if let baseURL = URL(string: base),
           let resolved = URL(string: specifier, relativeTo: baseURL) {
            return resolved.absoluteString
        }
        return specifier
    }
}

// MARK: - Built-in sample spider (pipeline smoke test)

enum SampleSpider {
    static let source = """
    // Muse One 内置示例 JS 插件：不访问任何影视站，只返回 Apple 官方示例流，
    // 用来验证插件管线（init/home/category/detail/search/play）是否通畅。
    var SAMPLE = 'https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8';
    function item(id, name) {
      return { vod_id: id, vod_name: name, vod_pic: '',
               vod_remarks: '示例', vod_year: '2026' };
    }
    async function init(ext) { log('sample spider init: ' + ext); }
    async function home(filter) {
      return JSON.stringify({
        class: [{ type_id: 'demo', type_name: '示例分类' }],
        list: [item('demo-1', '示例影片一'), item('demo-2', '示例影片二')]
      });
    }
    async function homeVod() { return home(true); }
    async function category(tid, pg, filter, extend) {
      return JSON.stringify({
        page: pg, pagecount: 1, limit: 20, total: 2,
        list: [item('demo-1', '示例影片一'), item('demo-2', '示例影片二')]
      });
    }
    async function detail(id) {
      return JSON.stringify({ list: [{
        vod_id: id, vod_name: '示例影片', vod_pic: '',
        vod_content: '这是 Muse One 内置示例插件返回的详情，播放的是 Apple 官方 HLS 示例流。',
        vod_play_from: '示例线路',
        vod_play_url: '第1集$' + id + '-ep1#第2集$' + id + '-ep2'
      }]});
    }
    async function search(wd, quick, pg) {
      var all = [item('demo-1', '示例影片一'), item('demo-2', '示例影片二')];
      return JSON.stringify({ list: all.filter(function (v) {
        return v.vod_name.indexOf(wd) >= 0 || wd === '示例';
      })});
    }
    async function play(flag, id, flags) {
      return JSON.stringify({ parse: 0, url: SAMPLE, header: {} });
    }
    export default { init: init, home: home, homeVod: homeVod,
                     category: category, detail: detail,
                     search: search, play: play };
    """
}
