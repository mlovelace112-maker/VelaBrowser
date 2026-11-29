import Foundation
import WebKit

/// Turns a community filter list (EasyList, EasyPrivacy…) into rules that
/// WebKit's built-in content blocker understands.
///
/// **Why convert?** Ad blockers like uBlock Origin and Adblock Plus share
/// lists written in a compact "filter" language, one rule per line:
///
///     ||doubleclick.net^              block everything from doubleclick.net
///     ||ads.example^$third-party      …only when another site loads it
///     @@||example.com/ads.js          an exception: never block this file
///     example.com##.sponsored-box     hide this box on example.com
///     ##.ad-banner                    hide this box on every site
///
/// WebKit wants the same ideas as JSON ("trigger" + "action"), so this file
/// translates each line. Lines that use features WebKit doesn't have (page
/// script injection, regular expressions with "or", header rewriting…) are
/// skipped; there are only a few hundred of those out of ~140,000.
///
/// This file only uses Foundation and WebKit (no Vela types), so the build
/// check on GitHub can compile the real lists with it too
/// (scripts/check-filter-lists.sh).
enum FilterListConverter {
    /// Bump when the conversion changes, so saved rules are rebuilt.
    static let version = 3

    struct Output {
        /// "Block this request" rules.
        var blockRules: [[String: Any]] = []
        /// "Hide this part of the page" rules.
        var hidingRules: [[String: Any]] = []
        /// "Never block this" rules. WebKit only applies an exception to rules
        /// that come before it *in the same list*, so these are added to the
        /// end of every chunk.
        var exceptionRules: [[String: Any]] = []
        /// Lines Vela couldn't use.
        var skipped = 0
    }

    // MARK: - Converting a whole list

    static func convert(_ text: String) -> Output {
        var output = Output()
        var genericSelectors: [String] = []
        var seenGeneric = Set<String>()
        // A selector hidden everywhere, except on these sites ("example.com#@#.ad").
        var genericExceptions: [String: Set<String>] = [:]
        // Selectors hidden only on some sites, grouped by their list of sites.
        var siteSelectors: [String: [String]] = [:]
        var siteDomains: [String: (ifDomains: [String], unlessDomains: [String])] = [:]
        var siteOrder: [String] = []

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { return }

            // Element hiding exceptions: "example.com#@#.selector"
            if let range = line.range(of: "#@#") {
                let domains = parseDomains(String(line[..<range.lowerBound]), separator: ",")
                let selector = String(line[range.upperBound...])
                guard !domains.ifDomains.isEmpty, isUsableSelector(selector) else {
                    output.skipped += 1
                    return
                }
                genericExceptions[selector, default: []].formUnion(domains.ifDomains)
                return
            }
            // Scriptlets and extended syntax (#?#, #$#, #%#) aren't supported by WebKit.
            if line.contains("#?#") || line.contains("#$#") || line.contains("#%#") {
                output.skipped += 1
                return
            }
            // Element hiding: "##.selector" or "a.com,b.com##.selector"
            if let range = line.range(of: "##") {
                let domainText = String(line[..<range.lowerBound])
                let selector = String(line[range.upperBound...])
                guard isUsableSelector(selector) else {
                    output.skipped += 1
                    return
                }
                if domainText.isEmpty {
                    if seenGeneric.insert(selector).inserted { genericSelectors.append(selector) }
                    return
                }
                let domains = parseDomains(domainText, separator: ",")
                guard !domains.ifDomains.isEmpty || !domains.unlessDomains.isEmpty else {
                    output.skipped += 1
                    return
                }
                // WebKit can't have "only on" and "except on" in one rule:
                // keep the sites it's for and drop the exceptions.
                let key = domains.ifDomains.isEmpty
                    ? "unless:" + domains.unlessDomains.joined(separator: ",")
                    : "if:" + domains.ifDomains.joined(separator: ",")
                if siteSelectors[key] == nil {
                    siteOrder.append(key)
                    if domains.ifDomains.isEmpty {
                        siteDomains[key] = (ifDomains: [String](), unlessDomains: domains.unlessDomains)
                    } else {
                        siteDomains[key] = (ifDomains: domains.ifDomains, unlessDomains: [String]())
                    }
                }
                siteSelectors[key, default: []].append(selector)
                return
            }
            // Everything else is a network rule.
            guard let rule = networkRule(line) else {
                output.skipped += 1
                return
            }
            if rule.isException {
                output.exceptionRules.append(rule.json)
            } else {
                output.blockRules.append(rule.json)
            }
        }

        // Hiding rules everywhere, in batches (one CSS rule per batch keeps
        // WebKit fast, and a bad selector can only spoil its own batch).
        let plain = genericSelectors.filter { genericExceptions[$0] == nil }
        for batch in plain.chunked(into: 100) {
            output.hidingRules.append(hide(batch, ifDomains: [], unlessDomains: []))
        }
        for selector in genericSelectors where genericExceptions[selector] != nil {
            let except = genericExceptions[selector]!.sorted().map { "*" + $0 }
            output.hidingRules.append(hide([selector], ifDomains: [], unlessDomains: except))
        }
        for key in siteOrder {
            let domains = siteDomains[key]!
            for batch in siteSelectors[key]!.chunked(into: 100) {
                output.hidingRules.append(hide(
                    batch,
                    ifDomains: domains.ifDomains.map { "*" + $0 },
                    unlessDomains: domains.unlessDomains.map { "*" + $0 }
                ))
            }
        }
        return output
    }

    private static func hide(_ selectors: [String], ifDomains: [String], unlessDomains: [String]) -> [String: Any] {
        var trigger: [String: Any] = ["url-filter": ".*"]
        if !ifDomains.isEmpty { trigger["if-domain"] = ifDomains }
        if !unlessDomains.isEmpty { trigger["unless-domain"] = unlessDomains }
        return [
            "trigger": trigger,
            "action": ["type": "css-display-none", "selector": selectors.joined(separator: ", ")],
        ]
    }

    // MARK: - Network rules

    struct NetworkRule {
        let json: [String: Any]
        let isException: Bool
    }

    /// WebKit's names for kinds of requests.
    static let allResourceTypes = [
        "document", "image", "style-sheet", "script", "font", "raw", "svg-document", "media", "popup", "ping", "websocket", "other",
    ]

    private static let resourceTypes: [String: [String]] = [
        "script": ["script"],
        "image": ["image", "svg-document"],
        "stylesheet": ["style-sheet"],
        "css": ["style-sheet"],
        "font": ["font"],
        "media": ["media"],
        "object": ["other"],
        "xmlhttprequest": ["raw"],
        "xhr": ["raw"],
        "subdocument": ["document"],
        "frame": ["document"],
        "ping": ["ping"],
        "beacon": ["ping"],
        "websocket": ["websocket"],
        "popup": ["popup"],
        "other": ["other"],
    ]

    static func networkRule(_ line: String) -> NetworkRule? {
        var text = Substring(line)
        let isException = text.hasPrefix("@@")
        if isException { text = text.dropFirst(2) }

        // Split "pattern$options". A "$" inside the address part is rare;
        // options never contain "/".
        var pattern = String(text)
        var optionText = ""
        if let dollar = text.lastIndex(of: "$") {
            let after = text[text.index(after: dollar)...]
            if !after.contains("/") {
                pattern = String(text[..<dollar])
                optionText = String(after)
            }
        }

        var trigger: [String: Any] = [:]
        var types = Set<String>()
        var excludedTypes = Set<String>()
        var ifDomains: [String] = []
        var unlessDomains: [String] = []
        var isDocumentException = false

        if !optionText.isEmpty {
            for option in optionText.split(separator: ",") {
                let parts = option.split(separator: "=", maxSplits: 1)
                var name = String(parts.first ?? "").lowercased()
                let value = parts.count > 1 ? String(parts[1]) : ""
                let negated = name.hasPrefix("~")
                if negated { name.removeFirst() }
                switch name {
                case "third-party", "3p":
                    trigger["load-type"] = [negated ? "first-party" : "third-party"]
                case "first-party", "1p":
                    trigger["load-type"] = [negated ? "third-party" : "first-party"]
                case "domain", "from":
                    let domains = parseDomains(value, separator: "|")
                    ifDomains = domains.ifDomains
                    unlessDomains = domains.unlessDomains
                    if ifDomains.isEmpty && unlessDomains.isEmpty { return nil }
                case "match-case":
                    trigger["url-filter-is-case-sensitive"] = true
                case "important", "all":
                    break
                case "document", "doc":
                    if isException && !negated {
                        isDocumentException = true
                    } else if negated {
                        excludedTypes.insert("document")
                    } else {
                        types.insert("document")
                    }
                default:
                    // Anything else (redirects, header changes, hiding
                    // exceptions…) can't be done by WebKit: skip the line.
                    guard let mapped = resourceTypes[name] else { return nil }
                    if negated { excludedTypes.formUnion(mapped) } else { types.formUnion(mapped) }
                }
            }
        }

        // "@@||example.com^$document": turn everything off on that site.
        if isDocumentException {
            guard let site = plainDomain(pattern) else { return nil }
            return NetworkRule(json: [
                "trigger": ["url-filter": ".*", "if-domain": ["*" + site]] as [String: Any],
                "action": ["type": "ignore-previous-rules"],
            ], isException: true)
        }

        var isDomainRule = false
        guard let filter = urlFilter(for: pattern, isDomainRule: &isDomainRule) else { return nil }
        trigger["url-filter"] = filter

        if !types.isEmpty {
            trigger["resource-type"] = allResourceTypes.filter { types.contains($0) }
        } else if !excludedTypes.isEmpty {
            trigger["resource-type"] = allResourceTypes.filter {
                !excludedTypes.contains($0) && $0 != "popup" && (isDomainRule || $0 != "document")
            }
        } else if !isDomainRule && !isException {
            // Like Adblock Plus: a rule about part of an address doesn't stop
            // you opening a page or a pop-up, only what the page loads. (A
            // whole ad company's address is blocked everywhere.)
            trigger["resource-type"] = allResourceTypes.filter { $0 != "document" && $0 != "popup" }
        }
        if !ifDomains.isEmpty {
            trigger["if-domain"] = ifDomains.map { "*" + $0 }
        } else if !unlessDomains.isEmpty {
            trigger["unless-domain"] = unlessDomains.map { "*" + $0 }
        }
        return NetworkRule(json: [
            "trigger": trigger,
            "action": ["type": isException ? "ignore-previous-rules" : "block"],
        ], isException: isException)
    }

    /// "||example.com^" → "example.com"
    static func plainDomain(_ pattern: String) -> String? {
        guard pattern.hasPrefix("||") else { return nil }
        var host = pattern.dropFirst(2)
        if host.hasSuffix("^") { host = host.dropLast() }
        guard !host.isEmpty, host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { return nil }
        return host.lowercased()
    }

    /// Turns a filter's address pattern into the small kind of regular
    /// expression WebKit accepts (no "|" for "or", no {n} counts, ASCII only).
    static func urlFilter(for pattern: String, isDomainRule: inout Bool) -> String? {
        guard pattern.allSatisfy(\.isASCII) else { return nil }
        // Real regular expressions ("/ads[0-9]+/") mostly use features WebKit lacks.
        if pattern.count > 2, pattern.hasPrefix("/"), pattern.hasSuffix("/") { return nil }

        var rest = Substring(pattern)
        var regex = ""
        var anchoredToDomain = false
        if rest.hasPrefix("||") {
            regex = "^[^:]+://+([^:/]+\\.)?"
            rest = rest.dropFirst(2)
            anchoredToDomain = true
        } else if rest.hasPrefix("|") {
            regex = "^"
            rest = rest.dropFirst()
        }
        var anchoredAtEnd = false
        if rest.hasSuffix("|") {
            anchoredAtEnd = true
            rest = rest.dropLast()
        }
        guard !rest.contains("|") else { return nil }

        // Is it just a domain, like "||ads.example.com^"?
        isDomainRule = anchoredToDomain && {
            var host = rest
            if host.hasSuffix("^") { host = host.dropLast() }
            return !host.isEmpty && host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        }()

        let characters = Array(rest)
        for (index, character) in characters.enumerated() {
            switch character {
            case "*":
                if !regex.hasSuffix(".*") { regex += ".*" }
            case "^":
                // A "separator": anything that isn't part of a word or number.
                // At the very end it could also mean "end of address", which
                // WebKit can't say together with a separator, so it's dropped
                // there (except after a domain, which is always followed by
                // "/" or ":").
                if index == characters.count - 1 && !isDomainRule {
                    break
                }
                regex += "[^a-zA-Z0-9_.%-]"
            case ".", "+", "?", "$", "(", ")", "[", "]", "{", "}", "\\":
                regex += "\\" + String(character)
            default:
                guard character.isLetter || character.isNumber || "/:-_=&;,%@~!'#".contains(character) else { return nil }
                regex.append(character)
            }
        }
        if anchoredAtEnd { regex += "$" }

        // A leading ".*" adds nothing (filters aren't anchored anyway).
        while regex.hasPrefix(".*") { regex.removeFirst(2) }
        if regex.hasSuffix(".*") && !regex.hasSuffix("\\.*") { regex.removeLast(2) }
        if regex.isEmpty || regex == "^" { return nil }
        return regex
    }

    // MARK: - Domains and selectors

    /// "a.com,~b.a.com" → only on a.com, but not on b.a.com.
    static func parseDomains(_ text: String, separator: Character) -> (ifDomains: [String], unlessDomains: [String]) {
        var include: [String] = []
        var exclude: [String] = []
        for entry in text.split(separator: separator) {
            var domain = entry.trimmingCharacters(in: .whitespaces).lowercased()
            let negated = domain.hasPrefix("~")
            if negated { domain.removeFirst() }
            // "example.*" (any ending) and odd entries can't be written for WebKit.
            guard !domain.isEmpty, domain.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { continue }
            if negated { exclude.append(domain) } else { include.append(domain) }
        }
        return (include.sorted(), exclude.sorted())
    }

    /// Selectors that use uBlock/AdGuard-only tricks (":has-text", ":xpath"…)
    /// would make WebKit reject the whole batch, so they're left out.
    private static let unsupportedSelectorParts = [
        ":-abp-", ":has-text", ":contains", ":xpath", ":upward", ":remove", ":style", ":matches-css",
        ":min-text-length", ":watch-attr", ":matches-path", ":others", ":if(", ":if-not", ":nth-ancestor",
        ":matches-attr", ":matches-media", ":-ext-", ":matches-prop", ":shadow", "{", "}",
    ]

    static func isUsableSelector(_ selector: String) -> Bool {
        guard !selector.isEmpty, selector.count < 1_000, selector.allSatisfy(\.isASCII),
              !selector.hasPrefix("+js"), !selector.hasPrefix("^") else { return false }
        let lower = selector.lowercased()
        if unsupportedSelectorParts.contains(where: { lower.contains($0) }) { return false }
        // Brackets and parentheses must pair up.
        var round = 0, square = 0
        var quote: Character?
        for character in selector {
            if let open = quote {
                if character == open { quote = nil }
                continue
            }
            switch character {
            case "\"", "'": quote = character
            case "(": round += 1
            case ")": round -= 1
            case "[": square += 1
            case "]": square -= 1
            default: break
            }
            if round < 0 || square < 0 { return false }
        }
        return round == 0 && square == 0 && quote == nil
    }

    // MARK: - Splitting into WebKit-sized lists

    /// WebKit takes up to 150,000 rules per list; smaller lists compile
    /// faster and a problem spoils less.
    static let rulesPerList = 40_000

    /// Splits the block and hiding rules into WebKit-sized pieces. Every
    /// piece becomes its own list, followed by all the exceptions.
    static func bodies(_ output: Output, exceptionCount: Int) -> [[[String: Any]]] {
        let all = output.blockRules + output.hidingRules
        return all.chunked(into: max(1_000, rulesPerList - exceptionCount))
    }
}

// MARK: - Compiling with WebKit

/// Compiles converted rules with WebKit. If WebKit refuses a list (one rule
/// it doesn't understand spoils the whole list), the list is split in half
/// and each half tried again, until the few bad rules are found and left out.
@MainActor
enum FilterListCompiler {
    struct Result {
        var lists: [WKContentRuleList] = []
        var droppedRules = 0
        var badRules: [[String: Any]] = []
    }

    /// Compiles one list made of `body` rules followed by `exceptions`
    /// (exceptions must already be known to compile: see `usableRules`).
    static func compile(body: [[String: Any]], exceptions: [[String: Any]], identifier: String,
                        store: WKContentRuleListStore, keepBadRules: Bool = false) async -> Result {
        var result = Result()
        await compile(body: body, exceptions: exceptions, identifier: identifier, store: store,
                      into: &result, keepBadRules: keepBadRules)
        return result
    }

    private static func compile(body: [[String: Any]], exceptions: [[String: Any]], identifier: String,
                                store: WKContentRuleListStore, into result: inout Result, keepBadRules: Bool) async {
        guard !body.isEmpty else { return }
        if let list = await compileOnce(body + exceptions, identifier: identifier, store: store) {
            result.lists.append(list)
            return
        }
        // Small enough: give up on these few rules.
        if body.count <= 8 {
            result.droppedRules += body.count
            if keepBadRules { result.badRules += body }
            return
        }
        let middle = body.count / 2
        await compile(body: Array(body[..<middle]), exceptions: exceptions, identifier: identifier + "a",
                      store: store, into: &result, keepBadRules: keepBadRules)
        await compile(body: Array(body[middle...]), exceptions: exceptions, identifier: identifier + "b",
                      store: store, into: &result, keepBadRules: keepBadRules)
    }

    /// The rules from this list that WebKit accepts (used to check the
    /// exceptions once, before they're copied into every list).
    static func usableRules(_ rules: [[String: Any]], store: WKContentRuleListStore, badRules: inout [[String: Any]]) async -> [[String: Any]] {
        guard !rules.isEmpty else { return [] }
        let identifier = "vela.filters.check"
        defer { store.removeContentRuleList(forIdentifier: identifier) { _ in } }
        if await compileOnce(rules, identifier: identifier, store: store) != nil { return rules }
        if rules.count == 1 {
            badRules += rules
            return []
        }
        let middle = rules.count / 2
        let first = await usableRules(Array(rules[..<middle]), store: store, badRules: &badRules)
        let second = await usableRules(Array(rules[middle...]), store: store, badRules: &badRules)
        return first + second
    }

    static func compileOnce(_ rules: [[String: Any]], identifier: String, store: WKContentRuleListStore) async -> WKContentRuleList? {
        guard let data = try? JSONSerialization.data(withJSONObject: rules),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<WKContentRuleList?, Never>) in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
