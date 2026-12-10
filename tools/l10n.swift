// SPDX-License-Identifier: GPL-3.0-or-later
//
// AltSpace's string catalog tool. The source of truth is `resources/Localization/*.json`; this
// script turns it into the `.lproj` folders the app bundle carries, and checks it.
//
//   swift tools/l10n.swift build <output-dir>   # writes <dir>/{en,pt-BR}.lproj/Localizable.{strings,stringsdict}
//   swift tools/l10n.swift check                # every entry translated, placeholders consistent, no duplicates
//   swift tools/l10n.swift lint [files…]        # UI literals in Sources that have no catalog entry
//
// Catalog format (one JSON object per file, any number of files; keys are the English source text,
// exactly as written in the code — `Text("Open")`, `String(localized: "\(n) windows")` → "%lld windows"):
//
//   "Arrange windows": "Organizar janelas"
//   "%lld windows": { "en": { "one": "%lld window", "other": "%lld windows" },
//                     "pt-BR": { "one": "%lld janela", "other": "%lld janelas" } }
//
// A plain entry needs no English: the key is the English text. A plural entry has exactly one
// integer placeholder (use positional `%1$lld`, `%2$@` when there are more arguments).
import Foundation

let languages = ["en", "pt-BR"]
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let catalogDir = root.appendingPathComponent("resources/Localization")

enum Value {
    case plain(String)                          // pt-BR text; English = key
    case plural([String: [String: String]])     // language → category → text
}

struct Entry { let key: String; let value: Value; let file: String }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("l10n: \(message)\n".utf8))
    exit(1)
}

func loadCatalog() -> (entries: [Entry], problems: [String]) {
    var entries: [Entry] = []
    var problems: [String] = []
    var seen: [String: String] = [:]
    let files = ((try? FileManager.default.contentsOfDirectory(at: catalogDir, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    if files.isEmpty { fail("no catalog files in \(catalogDir.path)") }
    for file in files {
        let name = file.lastPathComponent
        guard let data = try? Data(contentsOf: file) else { problems.append("\(name): unreadable"); continue }
        // JSONSerialization keeps the last of two equal keys silently; scan the text for repeats.
        if let text = String(data: data, encoding: .utf8) { problems += duplicateKeys(in: text, file: name) }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            problems.append("\(name): not a JSON object"); continue
        }
        for (key, raw) in object {
            if let other = seen[key] {
                // The same English text in two areas is fine when both translate it the same way.
                let mine = (raw as? String) ?? "\(raw)"
                if let previous = entries.first(where: { $0.key == key }), case .plain(let text) = previous.value, text == mine {
                    continue
                }
                problems.append("\(name): \"\(key)\" is also in \(other) with a different translation")
            }
            seen[key] = name
            if let text = raw as? String {
                entries.append(Entry(key: key, value: .plain(text), file: name))
            } else if let dict = raw as? [String: Any] {
                var plural: [String: [String: String]] = [:]
                for language in languages {
                    guard let forms = dict[language] as? [String: String] else {
                        problems.append("\(name): \"\(key)\" plural lacks \(language)"); continue
                    }
                    plural[language] = forms
                }
                entries.append(Entry(key: key, value: .plural(plural), file: name))
            } else {
                problems.append("\(name): \"\(key)\" has an unsupported value")
            }
        }
    }
    return (entries.sorted { $0.key < $1.key }, problems)
}

/// Top-level keys that occur twice in one file. JSONSerialization silently keeps the last one,
/// so this scans the raw text, tracking nesting depth so plural forms ("en", "pt-BR") don't count.
func duplicateKeys(in text: String, file: String) -> [String] {
    var counts: [String: Int] = [:]
    var depth = 0, inString = false, escaped = false
    var current = "", lastString: String?
    for ch in text {
        if inString {
            if escaped { escaped = false; current.append(ch) }
            else if ch == "\\" { escaped = true; current.append(ch) }
            else if ch == "\"" { inString = false; lastString = current }
            else { current.append(ch) }
            continue
        }
        switch ch {
        case "\"": inString = true; current = ""
        case "{", "[": depth += 1; lastString = nil
        case "}", "]": depth -= 1; lastString = nil
        case ":": if depth == 1, let key = lastString { counts[key, default: 0] += 1 }; lastString = nil
        case ",": lastString = nil
        default: break
        }
    }
    return counts.filter { $0.value > 1 }.map { "\(file): \"\($0.key)\" appears \($0.value) times" }
}

/// Format placeholders, normalised so `%1$@` and `%@` compare equal by type and order.
func placeholders(_ text: String) -> [String] {
    let pattern = try! NSRegularExpression(pattern: #"%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?(hh|h|ll|l|q|z|t|j)?([@dDiuUxXoOfeEgGcCsSpaA%])"#)
    var result: [(Int, String)] = []
    var next = 1
    for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        guard let conv = Range(match.range(at: 3), in: text) else { continue }
        let conversion = String(text[conv])
        if conversion == "%" { continue }
        let length = Range(match.range(at: 2), in: text).map { String(text[$0]) } ?? ""
        var position = next
        if let pos = Range(match.range(at: 1), in: text), let n = Int(text[pos]) { position = n } else { next += 1 }
        // Integer widths are interchangeable for translation purposes; the type class matters.
        let kind: String
        switch conversion {
        case "d", "D", "i", "u", "U", "x", "X", "o", "O": kind = "int" + (length.isEmpty ? "" : "")
        case "f", "e", "E", "g", "G", "a", "A": kind = "float"
        default: kind = conversion
        }
        result.append((position, kind))
    }
    return result.sorted { $0.0 < $1.0 }.map { "\($0.0):\($0.1)" }
}

func check(_ entries: [Entry]) -> [String] {
    var problems: [String] = []
    for entry in entries {
        let source = placeholders(entry.key)
        switch entry.value {
        case .plain(let text):
            if text.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("\(entry.file): \"\(entry.key)\" is empty") }
            if Set(placeholders(text)) != Set(source) {
                problems.append("\(entry.file): \"\(entry.key)\" → \"\(text)\": placeholders \(placeholders(text)) ≠ \(source)")
            }
        case .plural(let forms):
            if source.filter({ $0.hasSuffix("int") }).isEmpty {
                problems.append("\(entry.file): plural \"\(entry.key)\" has no integer placeholder")
            }
            for (language, variants) in forms {
                guard variants["other"] != nil else { problems.append("\(entry.file): plural \"\(entry.key)\" \(language) lacks \"other\""); continue }
                for (category, text) in variants {
                    // "one"/"zero" may spell the number out ("One window"), so fewer placeholders are fine.
                    let have = Set(placeholders(text))
                    let ok = category == "other" ? have == Set(source) : have.isSubset(of: Set(source))
                    if !ok { problems.append("\(entry.file): plural \"\(entry.key)\" \(language).\(category) placeholders \(placeholders(text)) ≠ \(source)") }
                }
            }
        }
    }
    return problems
}

func escapeStrings(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
}

func build(_ entries: [Entry], into output: URL) throws {
    let fm = FileManager.default
    for language in languages {
        let dir = output.appendingPathComponent("\(language).lproj")
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var strings = "/* Generated by tools/l10n.swift from resources/Localization — do not edit. */\n"
        var plurals: [String: Any] = [:]
        for entry in entries {
            switch entry.value {
            case .plain(let text):
                let value = language == "en" ? entry.key : text
                strings += "\"\(escapeStrings(entry.key))\" = \"\(escapeStrings(value))\";\n"
            case .plural(let forms):
                guard let variants = forms[language] else { continue }
                let intSpec = placeholders(entry.key).first { $0.hasSuffix("int") } ?? "1:int"
                let position = intSpec.split(separator: ":").first.map(String.init) ?? "1"
                var rule: [String: Any] = ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType",
                                           "NSStringFormatValueTypeKey": "lld"]
                for (category, text) in variants { rule[category] = text }
                plurals[entry.key] = ["NSStringLocalizedFormatKey": "%\(position)$#@n@", "n": rule]
            }
        }
        try strings.write(to: dir.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        let data = try PropertyListSerialization.data(fromPropertyList: plurals, format: .xml, options: 0)
        try data.write(to: dir.appendingPathComponent("Localizable.stringsdict"))
    }
}


// MARK: - Lint

/// UI-looking literals in the sources that the catalog does not know. Heuristic: the call shapes
/// AltSpace uses for visible text. Interpolations match any placeholder of the catalog key.
func lint(_ entries: [Entry], files: [URL]) -> [String] {
    let shapes = [
        #"\b(?:Text|Button|Toggle|Label|Picker|Section|Menu|SettingsGroup|SettingsRow|SettingsToggleRow|SettingsGroupLabel|NSMenuItem)\(\s*"((?:[^"\\]|\\.)*)""#,
        #"\b(?:String\(localized|loc\(|\.help\(|title:|detail:|message:|subtitle:|label:|placeholder:|prompt:|caption:|hint:)\s*:?\s*"((?:[^"\\]|\\.)*)""#,
    ].map { try! NSRegularExpression(pattern: $0) }
    let specifier = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[-+ 0#]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?[@dDiuUxXoOfeEgGcCsSpaA]"#)
    let interpolation = try! NSRegularExpression(pattern: #"\\\((?:[^()]|\([^()]*\))*\)"#)
    func shape(_ text: String, _ regex: NSRegularExpression) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\u{1}")
    }
    let known = Set(entries.map { shape($0.key, specifier) })
    var problems: [String] = []
    for file in files {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
        for (number, line) in text.components(separatedBy: "\n").enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") || line.contains("HotkeyLog") || line.contains("l10n-ignore") { continue }
            for regex in shapes {
                for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    guard let range = Range(match.range(at: 1), in: line) else { continue }
                    let literal = String(line[range]).replacingOccurrences(of: "\\\"", with: "\"")
                    // Only text a person reads: has a letter run, is not an identifier or a symbol name.
                    guard literal.range(of: #"[A-Za-z]{2,}"#, options: .regularExpression) != nil,
                          literal.contains(" ") || literal.first?.isUppercase == true,
                          literal.range(of: #"^[a-z0-9_.]+$"#, options: .regularExpression) == nil else { continue }
                    let key = shape(shape(literal, interpolation), specifier)
                    if !known.contains(key) {
                        problems.append("\(file.lastPathComponent):\(number + 1): \"\(literal)\"")
                    }
                }
            }
        }
    }
    return problems
}

let args = CommandLine.arguments.dropFirst()
let (entries, loadProblems) = loadCatalog()
switch args.first {
case "check":
    let problems = loadProblems + check(entries)
    if problems.isEmpty {
        print("l10n check PASS entries=\(entries.count) languages=\(languages.joined(separator: ","))")
    } else {
        problems.forEach { print("l10n: \($0)") }
        print("l10n check FAIL problems=\(problems.count)")
        exit(1)
    }
case "lint":
    var files = args.dropFirst().map { URL(fileURLWithPath: $0) }
    if files.isEmpty {
        let sources = root.appendingPathComponent("Sources/AltSpace")
        let all = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        files = all.filter { $0.pathExtension == "swift" && !$0.lastPathComponent.contains("SelfTest") }
            .sorted { $0.path < $1.path }
    }
    let problems = lint(entries, files: files)
    problems.forEach { print("missing: \($0)") }
    print("l10n lint \(problems.isEmpty ? "PASS" : "FOUND \(problems.count)") files=\(files.count)")
    if !problems.isEmpty { exit(1) }
case "build":
    guard let path = args.dropFirst().first else { fail("usage: l10n.swift build <output-dir>") }
    let problems = loadProblems + check(entries)
    if !problems.isEmpty { problems.forEach { print("l10n: \($0)") }; fail("catalog has \(problems.count) problem(s)") }
    do { try build(entries, into: URL(fileURLWithPath: path)) } catch { fail("\(error)") }
    print("l10n built \(entries.count) entries → \(path)")
default:
    fail("usage: swift tools/l10n.swift check | build <output-dir>")
}
