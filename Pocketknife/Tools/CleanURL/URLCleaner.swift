import Foundation
import PocketknifeKit

/// Removes tracking parameters from links and unwraps well-known redirect wrappers
/// (Google, Facebook, Reddit, YouTube…). Pure Foundation, no network: shorteners like
/// t.co or bit.ly can't be resolved offline and are left alone.
///
/// Only parameters known to be tracking-only are removed; everything else, and the
/// original percent-encoding, is kept exactly as it was.
enum URLCleaner {
    /// What `report(for:)` found.
    struct Result: Equatable {
        var original: URL
        var cleaned: URL
        /// Names of the query parameters that were removed (in order, may repeat).
        var removedParameters: [String]
        /// A redirect wrapper (google.com/url?q=…, l.facebook.com/l.php?u=…) was unwrapped.
        var unwrapped: Bool
        /// Amazon-style `/ref=…` path segments were dropped.
        var removedPathSegments: Int

        var changed: Bool { cleaned != original }
        /// Parameters removed plus unwrapped redirects, for "3 trackers removed".
        var removedCount: Int { removedParameters.count + removedPathSegments + (unwrapped ? 1 : 0) }
    }

    /// The cleaned link (the original if there was nothing to remove).
    static func clean(_ url: URL) -> URL {
        report(for: url).cleaned
    }

    /// Cleans `url` and says what was removed.
    static func report(for url: URL) -> Result {
        var current = url
        var unwrapped = false
        // Wrappers can be nested (a Google redirect to a Facebook redirect…); a few rounds is plenty.
        for _ in 0..<4 {
            guard let inner = unwrap(current) else { break }
            current = inner
            unwrapped = true
        }

        var removed: [String] = []
        var removedSegments = 0
        if var components = URLComponents(url: current, resolvingAgainstBaseURL: false) {
            let host = (components.host ?? "").lowercased()
            var modified = false

            if let items = components.percentEncodedQueryItems, !items.isEmpty {
                let kept = items.filter { item in
                    let name = item.name.removingPercentEncoding ?? item.name
                    if isTracking(name, host: host, path: components.percentEncodedPath) {
                        removed.append(name)
                        return false
                    }
                    return true
                }
                if kept.count != items.count {
                    components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
                    modified = true
                }
            }

            // amazon.com/Some-Product/dp/B000/ref=sr_1_1 → drop the ref segment.
            if hasLabel(host, "amazon") {
                let segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
                let keptSegments = segments.filter { !$0.lowercased().hasPrefix("ref=") }
                if keptSegments.count != segments.count {
                    removedSegments = segments.count - keptSegments.count
                    components.percentEncodedPath = keptSegments.joined(separator: "/")
                    modified = true
                }
            }

            if modified, let rebuilt = components.url {
                current = rebuilt
            } else if modified {
                removed = []
                removedSegments = 0
            }
        }

        return Result(original: url, cleaned: current, removedParameters: removed, unwrapped: unwrapped, removedPathSegments: removedSegments)
    }

    /// Parses `text` as a single http(s) link (surrounding whitespace and <> allowed).
    static func link(in text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<") && trimmed.hasSuffix(">") {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        guard !trimmed.isEmpty,
              trimmed.count < 8_000,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    // MARK: - Redirect wrappers

    /// If `url` is a known redirect wrapper, the link it points to.
    private static func unwrap(_ url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased()
        else { return nil }
        let path = components.path.lowercased()

        let candidates: [String]
        if hasLabel(host, "google") && path == "/url" {
            candidates = ["q", "url"]
        } else if (isDomain(host, "l.facebook.com") || isDomain(host, "lm.facebook.com") || isDomain(host, "l.messenger.com")) && path == "/l.php" {
            candidates = ["u"]
        } else if isDomain(host, "l.instagram.com") || isDomain(host, "l.threads.net") || isDomain(host, "l.threads.com") {
            candidates = ["u"]
        } else if isDomain(host, "out.reddit.com") {
            candidates = ["url"]
        } else if (isDomain(host, "youtube.com") || isDomain(host, "m.youtube.com")) && path == "/redirect" {
            candidates = ["q"]
        } else if isDomain(host, "slack-redir.net") && path == "/link" {
            candidates = ["url"]
        } else if isDomain(host, "steamcommunity.com") && path.hasPrefix("/linkfilter") {
            candidates = ["u", "url"]
        } else if isDomain(host, "t.umblr.com") && path == "/redirect" {
            candidates = ["z"]
        } else if isDomain(host, "linkedin.com") && path.hasPrefix("/redir/redirect") {
            candidates = ["url"]
        } else if isDomain(host, "safelinks.protection.outlook.com") {
            candidates = ["url"]
        } else if isDomain(host, "duckduckgo.com") && path == "/l/" {
            candidates = ["uddg"]
        } else {
            return nil
        }

        let items = components.queryItems ?? []
        for name in candidates {
            if let value = items.first(where: { $0.name == name })?.value,
               let target = link(in: value) {
                return target
            }
        }
        return nil
    }

    // MARK: - Tracking parameters

    /// Tracking parameters removed on every site.
    private static let globalNames: Set<String> = [
        // Ad click identifiers
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "ysclid",
        "twclid", "ttclid", "li_fat_id", "rdt_cid", "epik", "srsltid", "wickedid", "irclickid",
        "rb_clickid", "s_cid", "sc_cid",
        // Newsletters / marketing automation
        "mc_eid", "mc_cid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking",
        "mkt_tok", "vero_id", "vero_conv", "_openstat", "ml_subscriber", "ml_subscriber_hash",
        "oft_id", "oft_k", "oft_lk", "oft_d", "oft_c", "oft_ck", "oft_ids", "oft_sig",
        // Social share identifiers
        "igshid", "igsh",
        // Analytics linkers
        "_ga", "_gl", "_ke", "__s",
        // Matomo / Piwik
        "pk_campaign", "pk_kwd", "pk_source", "pk_medium", "pk_content", "pk_cid",
        // Alibaba / AliExpress / Taobao
        "spm", "scm", "scm_id",
    ]

    /// Tracking parameter prefixes removed on every site.
    private static let globalPrefixes = ["utm_", "oly_", "mtm_", "hsa_"]

    /// Parameters that are tracking only on certain sites (elsewhere they may mean something).
    private static func hostNames(for host: String, path: String) -> Set<String> {
        var names: Set<String> = []
        if isDomain(host, "spotify.com") || isDomain(host, "youtube.com") || isDomain(host, "youtu.be") {
            names.insert("si")
        }
        if isDomain(host, "spotify.com") {
            names.formUnion(["context", "nd"])
        }
        if isDomain(host, "youtube.com") || isDomain(host, "youtu.be") {
            names.formUnion(["feature", "pp", "ab_channel"])
        }
        if isDomain(host, "twitter.com") || isDomain(host, "x.com") {
            names.formUnion(["ref_src", "ref_url", "s", "t", "src", "cxt"])
        }
        if hasLabel(host, "amazon") {
            names.formUnion(["ref", "ref_", "pd_rd_r", "pd_rd_w", "pd_rd_wg", "pd_rd_i", "pd_rd_p",
                             "pf_rd_p", "pf_rd_r", "pf_rd_s", "pf_rd_t", "pf_rd_i", "pf_rd_m",
                             "_encoding", "content-id", "linkcode", "linkid", "camp", "creative",
                             "creativeasin", "ascsubtag", "smid", "social_share", "starsleft", "skipTwisterOG"])
            let lowerPath = path.lowercased()
            if lowerPath.contains("/dp/") || lowerPath.contains("/gp/product") {
                names.formUnion(["qid", "sr", "sprefix", "crid", "dib", "dib_tag", "keywords"])
            }
        }
        if isDomain(host, "reddit.com") {
            names.formUnion(["share_id", "ref", "ref_source", "ref_campaign", "rdt"])
        }
        if isDomain(host, "facebook.com") || isDomain(host, "instagram.com") || isDomain(host, "threads.net") || isDomain(host, "threads.com") {
            names.formUnion(["mibextid", "rdid", "__cft__", "__tn__", "sfnsn", "ref", "xmt", "slof"])
        }
        if isDomain(host, "linkedin.com") {
            names.formUnion(["trk", "trkinfo", "trkemail", "lipi", "trackingid", "refid", "midtoken", "midsig", "eid", "rcm"])
        }
        if isDomain(host, "tiktok.com") {
            names.formUnion(["_r", "_t", "is_from_webapp", "sender_device", "web_id", "is_copy_url", "share_app_id",
                             "share_item_id", "share_link_id", "timestamp", "u_code", "user_id", "sec_user_id", "tt_from"])
        }
        if isDomain(host, "medium.com") {
            names.formUnion(["source", "sk"])
        }
        if hasLabel(host, "ebay") {
            names.formUnion(["_trkparms", "_trksid", "mkevt", "mkcid", "mkrid", "campid", "toolid", "customid", "amdata"])
        }
        if hasLabel(host, "aliexpress") || hasLabel(host, "taobao") || hasLabel(host, "tmall") || hasLabel(host, "alibaba") {
            names.formUnion(["pvid", "algo_pvid", "algo_expid", "aff_trace_key", "aff_platform", "terminal_id",
                             "gatewayadapt", "_randl_shipto", "btsid", "ws_ab_test", "sk", "aff_fcid", "aff_fsk"])
        }
        if isDomain(host, "imdb.com") {
            names.formUnion(["ref_", "pf_rd_m", "pf_rd_p", "pf_rd_r", "pf_rd_s", "pf_rd_t", "pf_rd_i"])
        }
        if isDomain(host, "producthunt.com") || isDomain(host, "goodreads.com") || isDomain(host, "github.com") {
            names.insert("ref")
        }
        if isDomain(host, "bing.com") {
            names.formUnion(["form", "cvid", "pc", "sk", "sp", "ghc", "lq", "qs", "sc"])
        }
        return names
    }

    private static func isTracking(_ name: String, host: String, path: String) -> Bool {
        let lower = name.lowercased()
        if globalNames.contains(lower) { return true }
        if globalPrefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        return hostNames(for: host, path: path).contains { $0.lowercased() == lower }
    }

    // MARK: - Host helpers

    /// `host` is `domain` or a subdomain of it.
    private static func isDomain(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    /// `host` has `label` as one of its non-TLD labels (amazon.co.uk, www.google.de…).
    private static func hasLabel(_ host: String, _ label: String) -> Bool {
        let labels = host.split(separator: ".")
        return labels.dropLast().contains { $0 == label }
    }
}
