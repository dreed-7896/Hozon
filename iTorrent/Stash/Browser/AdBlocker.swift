//
//  AdBlocker.swift
//  Hozon
//
//  Blocks ads four ways:
//  1. Network: a WebKit content blocker built from ad, tracker, pop-under and video-ad servers
//     (bundled lists, refreshed weekly from Peter Lowe's and AdAway's lists), plus ad-script
//     paths that pop-under networks serve from ever-changing domains.
//  2. Cosmetic: common ad containers are hidden so pages don't keep empty boxes.
//  3. Scripts: YouTube's ad data is stripped from player responses and leftover ads are skipped;
//     invisible full-page links that hijack the first tap (pop-unders) are removed.
//  4. Pop-ups and ad redirects are blocked by the browser itself (see BrowserViewController).
//  Cross-site pop-ups are blocked by the browser itself (see BrowserViewController).
//  Sites the user turns it off for are exempted from all three.
//

import Foundation
import WebKit

enum AdBlocker {
    // MARK: - Hosts

    private static var updatedHostsURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Browser", isDirectory: true).appendingPathComponent("adhosts.txt")
    }

    /// Plain domain lists and hosts files ("0.0.0.0 ads.example.com") alike.
    private static func parse(_ text: String) -> Set<String> {
        let addresses: Set<String> = ["0.0.0.0", "127.0.0.1", "::1", "::"]
        let ignored: Set<String> = ["localhost", "localhost.localdomain", "local", "broadcasthost", "0.0.0.0"]
        return Set(text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            var content = line.trimmingCharacters(in: .whitespaces)
            if let hash = content.firstIndex(of: "#") { content = String(content[..<hash]) }
            let parts = content.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { $0.lowercased() }
            guard let first = parts.first else { return nil }
            let host = addresses.contains(first) ? (parts.count > 1 ? parts[1] : "") : first
            guard host.contains("."), !ignored.contains(host), !host.hasPrefix("."), !host.contains("/") else { return nil }
            return host
        })
    }

    private static func bundled(_ name: String) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "txt")
            ?? Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "Resources") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Bundled hosts plus the latest downloaded lists.
    static let hosts: Set<String> = {
        var result = Set<String>()
        for name in ["adhosts", "adhosts-extra"] { if let text = bundled(name) { result.formUnion(parse(text)) } }
        if let text = try? String(contentsOf: updatedHostsURL, encoding: .utf8) { result.formUnion(parse(text)) }
        // A host whose parent is listed is already covered by the parent's rule.
        return result.filter { host in
            var parent = host
            while let dot = parent.firstIndex(of: ".") {
                parent = String(parent[parent.index(after: dot)...])
                guard parent.contains(".") else { return true }
                if result.contains(parent) { return false }
            }
            return true
        }
    }()

    /// True when `host` or one of its parent domains is an ad server.
    static func isAdHost(_ host: String?) -> Bool {
        guard var host = host?.lowercased() else { return false }
        while true {
            if hosts.contains(host) { return true }
            guard let dot = host.firstIndex(of: ".") else { return false }
            host = String(host[host.index(after: dot)...])
            if !host.contains(".") { return false }
        }
    }

    /// Downloads fresh server lists at most once a week. They take effect on the next launch.
    static func refreshListIfNeeded() {
        let key = "browser.adHostsUpdated.v2"
        let last = UserDefaults.standard.object(forKey: key) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 7 * 24 * 3600 else { return }
        let sources = [
            "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=nohtml&showintro=0&mimetype=plaintext",
            "https://adaway.org/hosts.txt"
        ].compactMap(URL.init(string:))
        Task.detached(priority: .background) {
            var combined = Set<String>()
            for url in sources {
                guard let result = try? await URLSession.shared.data(from: url),
                      (result.1 as? HTTPURLResponse)?.statusCode == 200,
                      let text = String(data: result.0, encoding: .utf8) else { continue }
                let hosts = parse(text)
                if hosts.count > 1000 { combined.formUnion(hosts) }
            }
            guard combined.count > 1000 else { return }
            let text = combined.sorted().joined(separator: "\n")
            try? FileManager.default.createDirectory(at: updatedHostsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: updatedHostsURL, options: .atomic)
            UserDefaults.standard.set(Date(), forKey: key)
        }
    }

    // MARK: - Content rules

    private static let genericHide = [
        "ins.adsbygoogle", ".adsbygoogle", "[id^=\"google_ads_iframe\"]", "[id^=\"div-gpt-ad\"]", "div[data-ad-slot]",
        "div[data-google-query-id]", "[data-ad-unit]", "[data-adunit]", ".ad-slot", ".ad-banner", ".ad-unit", ".adsbox",
        ".advertisement", ".ad-container", "#ad-container", ".ads-container", ".banner-ad", ".top-ad", ".sticky-ad",
        ".adunit", "amp-ad", "amp-embed[type=\"taboola\"]", "amp-sticky-ad", "[id^=\"taboola-\"]", ".trc_rbox_container",
        ".OUTBRAIN", "[data-widget-id^=\"outbrain\"]", ".ob-widget", "iframe[src*=\"doubleclick.net\"]",
        "iframe[src*=\"googlesyndication.com\"]", "iframe[src*=\"amazon-adsystem.com\"]", "[aria-label=\"Advertisement\"]",
        "[aria-label=\"advertisement\"]", ".mgbox", "[id^=\"mgid_\"]", ".sponsored-ad", "#player-ads", ".video-ads",
        ".ad_banner", ".adBanner", ".ads-banner", ".ad-wrapper", ".ad-box", ".adbox", ".ad_container", ".adslot", ".ad-placeholder",
        ".adsense", ".advert", ".advertising", ".native-ad", ".GoogleActiveViewElement", "[data-ad-module]", "[data-ad-name]",
        "[data-ad-placement]", "[data-google-av-cxn]", "[id^=\"ezoic-pub-ad\"]", ".ezoic-ad", ".adthrive", ".adthrive-ad",
        "[id^=\"AdThrive_\"]", ".mv-ad-box", "[id^=\"mv-ad\"]", ".taboola", "[id*=\"taboola\"]", ".outbrain",
        "a[href*=\"//ad.doubleclick.net/\"]", "a[href*=\"googleadservices.com/pagead\"]", "iframe[src*=\"/ads/\"]",
        "iframe[id^=\"google_ads\"]", "iframe[src*=\"adsterra\"]", "iframe[src*=\"exoclick\"]", "iframe[src*=\"juicyads\"]",
        "[class^=\"adsbygoogle\"]", "div[id^=\"adngin-\"]", "div[id^=\"gpt-ad\"]", "div[id^=\"ad_unit\"]", ".fc-ab-root",
        "#ad_position_box", ".ad-sticky", ".sticky-ads", ".ad-footer", ".footer-ad", ".header-ad", ".sidebar-ad", ".in-article-ad",
        "[class*=\"AdSlot\"]", "[id*=\"AdSlot\"]", ".adsbyvli", "[data-adbridg-ad-class]", ".pb-slot", ".htl-ad"
    ]

    /// Ad scripts served from ever-changing domains, recognised by their path. Third-party requests only.
    private static let pathFilters = [
        "/afu\\.php\\?", "/ntfc\\.php\\?", "/invoke\\.js", "/pagead/js/adsbygoogle\\.js", "/adsbygoogle\\.js",
        "/show_ads\\.js", "/prebid[0-9.]*(\\.min)?\\.js", "/pop(under)?\\.min\\.js", "/popunder[^/]*\\.js",
        "/vast\\.php\\?", "/watch\\.[0-9]+\\.js", "/ad_status\\.js", "/pubads_impl", "/ima3\\.js", "/ima3_dai\\.js"
    ]

    private static let youtubeHide = [
        "ytd-ad-slot-renderer", "ytm-ad-slot-renderer", "ad-slot-renderer", "ytm-promoted-sparkles-web-renderer",
        "ytm-promoted-video-renderer", "ytm-companion-ad-renderer", "ytd-in-feed-ad-layout-renderer", "ytd-banner-promo-renderer",
        "ytm-statement-banner-renderer", "ytd-promoted-sparkles-web-renderer", "ytd-player-legacy-desktop-watch-ads-renderer",
        ".ytp-ad-module", ".ytp-ad-overlay-container", "ytm-paid-content-overlay-renderer", "ytd-merch-shelf-renderer",
        "#masthead-ad", "ytm-mealbar-promo-renderer"
    ]

    static func rules(allowlist: [String]) -> String {
        var rules: [[String: Any]] = hosts.sorted().map { host -> [String: Any] in
            let escaped = host.replacingOccurrences(of: ".", with: "\\.").replacingOccurrences(of: "-", with: "\\-")
            return ["trigger": ["url-filter": "^https?://([^/]*\\.)?" + escaped + "[:/]"], "action": ["type": "block"]]
        }
        for filter in pathFilters {
            rules.append(["trigger": ["url-filter": filter, "load-type": ["third-party"]], "action": ["type": "block"]])
        }
        rules.append(["trigger": ["url-filter": ".*"], "action": ["type": "css-display-none", "selector": genericHide.joined(separator: ",")]])
        rules.append(["trigger": ["url-filter": ".*", "if-domain": ["*youtube.com"]],
                      "action": ["type": "css-display-none", "selector": youtubeHide.joined(separator: ",")]])
        if !allowlist.isEmpty {
            rules.append(["trigger": ["url-filter": ".*", "if-domain": allowlist.map { "*" + $0 }],
                          "action": ["type": "ignore-previous-rules"]])
        }
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static var cache: [String: WKContentRuleList] = [:]

    /// The compiled rule list for the current allowlist (compiled once, then loaded from WebKit's store).
    static func ruleList(allowlist: [String]) async -> WKContentRuleList? {
        let sortedList = allowlist.sorted()
        let signature = "\(hosts.count)-" + sortedList.joined(separator: ",")
        let identifier = "HozonAdBlock.v3." + stableHash(signature)
        if let cached = cache[identifier] { return cached }
        guard let store = WKContentRuleListStore.default() else { return nil }
        let existing: WKContentRuleList? = await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in continuation.resume(returning: list) }
        }
        if let existing { cache[identifier] = existing; return existing }
        let source = rules(allowlist: sortedList)
        let compiled: WKContentRuleList? = await withCheckedContinuation { continuation in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: source) { list, error in
                if let error { print("Ad block rules: \(error)") }
                continuation.resume(returning: list)
            }
        }
        if let compiled { cache[identifier] = compiled }
        return compiled
    }

    private static func stableHash(_ text: String) -> String {
        var value: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 { value = (value ^ UInt64(byte)) &* 1_099_511_628_211 }
        return String(value, radix: 36)
    }
}

/// Scripts injected into pages, rebuilt when the related settings change.
enum PageScripts {
    /// Removes YouTube's ad payload before the player sees it and skips any ad that still plays.
    static func youtube(allowlist: [String]) -> String {
        let skipped = allowlist.contains("youtube.com") ? "true" : "false"
        return """
        (function () {
          if (\(skipped) || !/(^|\\.)youtube\\.com$/.test(location.hostname)) { return; }
          var keys = ["adPlacements", "adSlots", "playerAds", "adBreakHeartbeatParams", "adBreakParams"];
          function prune(o) {
            if (!o || typeof o !== "object") { return o; }
            keys.forEach(function (k) { if (k in o) { try { delete o[k]; } catch (e) {} } });
            if (o.playerResponse) { prune(o.playerResponse); }
            if (Array.isArray(o)) { o.forEach(prune); }
            return o;
          }
          var parse = JSON.parse;
          JSON.parse = function () { var r = parse.apply(this, arguments); try { prune(r); } catch (e) {} return r; };
          var json = Response.prototype.json;
          Response.prototype.json = function () {
            return json.apply(this, arguments).then(function (r) { try { prune(r); } catch (e) {} return r; });
          };
          var initial;
          try {
            Object.defineProperty(window, "ytInitialPlayerResponse", {
              configurable: true,
              get: function () { return initial; },
              set: function (v) { initial = prune(v); }
            });
          } catch (e) {}
          setInterval(function () {
            var player = document.querySelector(".ad-showing, .ad-interrupting");
            if (player) {
              var video = player.querySelector("video");
              if (video && isFinite(video.duration) && video.duration > 0) { video.muted = true; video.currentTime = video.duration; }
            }
            var skip = document.querySelector(".ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button, .ytm-skip-ad-button, button.ytp-ad-skip-button-container");
            if (skip) { skip.click(); }
            var overlay = document.querySelector(".ytp-ad-overlay-close-button");
            if (overlay) { overlay.click(); }
          }, 400);
        })();
        """
    }

    /// Removes invisible full-page links that open an ad on the first tap (pop-unders, tab-unders).
    static let tapGuardSource = #"""
    (function () {
      if (window.__hozonTapGuard) { return; }
      window.__hozonTapGuard = true;
      function crossSite(a) {
        try {
          var host = new URL(a.href, location.href).hostname.split(".").slice(-2).join(".");
          return host !== location.hostname.split(".").slice(-2).join(".");
        } catch (e) { return false; }
      }
      function invisible(el, style) {
        if (parseFloat(style.opacity) < 0.1) { return true; }
        var bg = style.backgroundColor;
        var clear = bg === "transparent" || /rgba\([^)]*,\s*0\)$/.test(bg);
        return clear && style.backgroundImage === "none" && !el.querySelector("img,video,picture,svg,canvas") && !(el.textContent || "").trim();
      }
      document.addEventListener("pointerdown", function (event) {
        var el = event.target;
        for (var depth = 0; el && el !== document.body && depth < 4; depth += 1, el = el.parentElement) {
          if (el.tagName !== "A" || !el.href || !crossSite(el)) { continue; }
          var style = getComputedStyle(el);
          if (style.position !== "fixed" && style.position !== "absolute") { continue; }
          var rect = el.getBoundingClientRect();
          var covers = rect.width * rect.height > window.innerWidth * window.innerHeight * 0.4;
          if (covers && invisible(el, style)) {
            el.remove();
            event.preventDefault();
            event.stopImmediatePropagation();
            return;
          }
        }
      }, true);
    })();
    """#

    /// The page's best icon: apple-touch-icon, else the largest declared favicon.
    static let bestIcon = """
    (function () {
      var best = null, size = 0;
      document.querySelectorAll("link[rel~='icon'], link[rel~='apple-touch-icon'], link[rel='apple-touch-icon-precomposed']").forEach(function (link) {
        var declared = parseInt(((link.sizes && link.sizes.value) || "").split("x")[0], 10);
        var s = declared || (link.rel.indexOf("apple") >= 0 ? 180 : 16);
        if (link.href && s > size) { size = s; best = link.href; }
      });
      return best;
    })();
    """

    /// The tap guard, skipped on sites where the user allowed ads.
    static func tapGuard(allowlist: [String]) -> String {
        let sites = allowlist.map { "\"\($0)\"" }.joined(separator: ",")
        return "if (![\(sites)].some(function (s) { var h = location.hostname.replace(/^(www|m)\\./, \"\"); return h === s || h.endsWith(\".\" + s); })) {\n" + tapGuardSource + "\n}"
    }

    /// Installs the sniffer, ad scripts and dark pages on a content controller (replacing earlier ones).
    static func install(on controller: WKUserContentController) {
        let store = BrowserStore.shared
        controller.removeAllUserScripts()
        controller.addUserScript(MediaSniffer.userScript)
        controller.addUserScript(PlayerHandoff.userScript)
        if store.adBlockEnabled {
            controller.addUserScript(WKUserScript(source: youtube(allowlist: store.adBlockAllowlist),
                                                  injectionTime: .atDocumentStart, forMainFrameOnly: true))
            controller.addUserScript(WKUserScript(source: tapGuard(allowlist: store.adBlockAllowlist),
                                                  injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if store.darkPages {
            controller.addUserScript(WKUserScript(source: DarkPages.startScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
    }
}

/// The rule list currently attached to web views, kept so new tabs can attach it synchronously.
enum AdBlockCache {
    static var list: WKContentRuleList?

    @discardableResult
    static func prepare() async -> WKContentRuleList? {
        list = await AdBlocker.ruleList(allowlist: BrowserStore.shared.adBlockAllowlist)
        return list
    }
}
