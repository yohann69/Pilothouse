import Foundation
import PilothouseFixtures
import PilothouseKit

// pilothouse-fixtures: record, anonymize, check and serve API fixtures. See Fixtures/README.md.

let usage = """
usage:
  pilothouse-fixtures serve --dataset <dir> [--base-port <p>] [--delay <ms>] [--fault [<glob>=]<401|500|timeout|malformed|reset>]...
                            [--only radarr,sonarr,...] [--no-rebase]
  pilothouse-fixtures record --kind radarr|sonarr|prowlarr|seerr|qbittorrent --url <base> [--apikey <k>]
                            [--username <u> --password <p>] --out <raw-dir> [--torrent-details <n>]
  pilothouse-fixtures anonymize --raw <raw-dir> --out <dataset-dir> [--name <n>] [--seed <n>] [--secrets-env VAR,VAR]
  pilothouse-fixtures derive-empty --from <dataset-dir> --out <dataset-dir>
  pilothouse-fixtures check [--root <fixtures-dir>]

`record` writes RAW responses (secrets included) to <raw-dir>/<kind>/: keep it outside the repository and
delete it once `anonymize` has produced the dataset. `--apikey` may be omitted when PILOTHOUSE_APIKEY is set.
"""

struct Args {
    var command: String
    var values: [String: [String]] = [:]
    var flags: Set<String> = []

    init(_ argv: [String]) {
        command = argv.first ?? "help"
        var i = 1
        while i < argv.count {
            let a = argv[i]
            if a.hasPrefix("--") {
                let key = String(a.dropFirst(2))
                if i + 1 < argv.count, !argv[i + 1].hasPrefix("--") {
                    values[key, default: []].append(argv[i + 1]); i += 2
                } else { flags.insert(key); i += 1 }
            } else { i += 1 }
        }
    }

    func value(_ k: String) -> String? { values[k]?.last }
    func require(_ k: String) -> String {
        guard let v = value(k) else { fail("missing --\(k)") }
        return v
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n\n\(usage)\n".utf8))
    exit(2)
}

func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

func url(_ path: String) -> URL { URL(fileURLWithPath: path).standardizedFileURL }

let args = Args(Array(CommandLine.arguments.dropFirst()))

switch args.command {
case "serve":
    #if canImport(Network)
    let dir = url(args.require("dataset"))
    let faults = (args.values["fault"] ?? []).map { spec -> FixtureFault in
        guard let f = FixtureFault.parse(spec) else { fail("bad --fault \(spec)") }
        return f
    }
    let dataset: FixtureDataset
    do {
        dataset = try FixtureDataset.load(dir, rebase: !args.flags.contains("no-rebase"), extraFaults: faults,
                                          delayMs: Int(args.value("delay") ?? "0") ?? 0)
    } catch { fail("cannot load \(dir.path): \(error)") }
    let only = args.value("only").map { Set($0.split(separator: ",").compactMap { FixtureKind(rawValue: String($0)) }) }
    let cluster = FixtureCluster(dataset: dataset)
    do {
        try await cluster.start(only: only, basePort: args.value("base-port").flatMap(UInt16.init))
    } catch { fail("cannot bind: \(error)") }
    log("Serving dataset '\(dataset.manifest.name)' on 127.0.0.1 (Ctrl-C to stop):")
    for kind in FixtureKind.allCases {
        if let u = cluster.url(kind) { print("  \(kind.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0)) \(u)") }
    }
    print("Any API key works; qBittorrent accepts any login.")
    fflush(stdout)
    while true { try await Task.sleep(for: .seconds(3600)) }
    #else
    fail("serve needs Network.framework (macOS). Use FixtureEngine directly on other platforms.")
    #endif

case "record":
    guard let kind = FixtureKind(rawValue: args.require("kind")) else { fail("unknown --kind") }
    let out = url(args.require("out"))
    let apiKey = args.value("apikey") ?? ProcessInfo.processInfo.environment["PILOTHOUSE_APIKEY"] ?? ""
    let config = ServiceConfig(kind: kind.serviceKind, url: args.require("url"), apiKey: apiKey,
                               username: args.value("username") ?? "", password: args.value("password") ?? "",
                               allowInvalidCertificates: true, timeout: 60)
    let recorder = Recorder(kind: kind, config: config, torrentDetails: Int(args.value("torrent-details") ?? "25") ?? 25, log: log)
    log("Recording \(kind.rawValue) (GET only)…")
    let rec = try await recorder.record()
    try FixtureWriter.write(kind: kind, routes: rec.routes, to: out.appendingPathComponent(kind.rawValue), pretty: false)
    if kind == .seerr {
        let cat = await recorder.recordCatalogDetails()
        try FixtureWriter.write(kind: .seerr, routes: cat.routes, to: out.appendingPathComponent("seerr-catalog"), pretty: false)
    }
    try Data(ISO8601DateFormatter().string(from: Date()).utf8).write(to: out.appendingPathComponent("recorded-at.txt"))
    log("Wrote \(rec.routes.count) raw responses to \(out.path)/\(kind.rawValue) — NOT anonymized, do not commit.")

case "anonymize":
    let raw = url(args.require("raw"))
    let out = url(args.require("out"))
    var input: [FixtureKind: Anonymizer.Routes] = [:]
    for kind in FixtureKind.allCases {
        let dir = raw.appendingPathComponent(kind.rawValue)
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("routes.json").path) {
            input[kind] = try FixtureWriter.readRoutes(from: dir).1
        }
    }
    guard !input.isEmpty else { fail("no recordings under \(raw.path)") }
    let catalogDir = raw.appendingPathComponent("seerr-catalog")
    let catalog = FileManager.default.fileExists(atPath: catalogDir.appendingPathComponent("routes.json").path)
        ? try FixtureWriter.readRoutes(from: catalogDir).1 : []
    let recordedAt = (try? String(contentsOf: raw.appendingPathComponent("recorded-at.txt"), encoding: .utf8))
        .flatMap { ISO8601DateFormatter().date(from: $0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? Date()
    let env = ProcessInfo.processInfo.environment
    let secrets = (args.value("secrets-env") ?? "").split(separator: ",").compactMap { env[String($0)] }.filter { !$0.isEmpty }
    let anon = Anonymizer(options: .init(seed: UInt64(args.value("seed") ?? "2026") ?? 2026, recordedAt: recordedAt, secrets: secrets))
    let result = anon.run(input, catalogDetails: catalog)
    let leaks = anon.leaks(in: result)
    var services: [FixtureServiceEntry] = []
    for kind in FixtureKind.allCases {
        guard let routes = result[kind] else { continue }
        try FixtureWriter.write(kind: kind, routes: routes, to: out.appendingPathComponent(kind.rawValue))
        services.append(FixtureServiceEntry(kind: kind, port: kind.defaultPort, dir: kind.rawValue))
    }
    let manifest = FixtureManifest(name: args.value("name") ?? out.lastPathComponent,
                                   description: "Anonymized recording (see Fixtures/README.md).",
                                   anchor: Anonymizer.anchorString, services: services)
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try e.encode(manifest).write(to: out.appendingPathComponent("manifest.json"))
    // Hashes of the recording's real names so the privacy test can catch regressions without storing them.
    let deny = out.deletingLastPathComponent().appendingPathComponent(PrivacyScanner.denylistFile)
    var hashes = Set((try? String(contentsOf: deny, encoding: .utf8))?.split(whereSeparator: \.isNewline).map(String.init) ?? [])
    for n in anon.denylistNames { hashes.formUnion(PrivacyScanner.denylistEntries(n)) }
    try Data((hashes.sorted().joined(separator: "\n") + "\n").utf8).write(to: deny)
    for w in anon.warnings { log("warning: \(w)") }
    if leaks.isEmpty { log("Anonymized \(result.values.map(\.count).reduce(0, +)) responses into \(out.path). No leaks found.") }
    else { log("LEAKS (\(leaks.count)) — do not commit:"); leaks.prefix(50).forEach { log("  " + $0) }; exit(1) }

case "derive-empty":
    let from = url(args.require("from")), out = url(args.require("out"))
    let source = try FixtureManifest.load(from: from)
    var services: [FixtureServiceEntry] = []
    for entry in source.services {
        guard let dir = entry.dir else { continue }
        let (kind, routes) = try FixtureWriter.readRoutes(from: from.appendingPathComponent(dir).standardizedFileURL)
        try FixtureWriter.write(kind: kind, routes: EmptyDataset.make(from: routes, kind: kind), to: out.appendingPathComponent(kind.rawValue))
        services.append(FixtureServiceEntry(kind: kind, port: entry.port, dir: kind.rawValue))
    }
    let manifest = FixtureManifest(name: out.lastPathComponent, description: "A freshly installed stack: no media, torrents, requests or history.",
                                   anchor: source.anchor, services: services)
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try e.encode(manifest).write(to: out.appendingPathComponent("manifest.json"))
    log("Wrote \(out.path)")

case "check":
    let root = url(args.value("root") ?? "Fixtures")
    let findings = PrivacyScanner.scan(root: root)
    if findings.isEmpty { print("Privacy check passed: \(root.path)") }
    else { findings.forEach { print($0) }; exit(1) }

default:
    print(usage)
}
