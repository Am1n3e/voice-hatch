import Foundation
import Yams

public struct Configuration: Decodable, Equatable {
    public struct Recording: Decodable, Equatable {
        public let input_device: String
        public let max_duration_seconds: Int
    }
    public struct Transcription: Decodable, Equatable {
        public let engine: String
        public let model: String
    }
    public struct Cleanup: Decodable, Equatable {
        public let provider: String
        public let default_profile: String?
        public let base_url: String
        public let model: String
        public let temperature: Double
        public let timeout_seconds: Int
    }
    public let version: Int
    public let shortcut: String
    public let recording: Recording
    public let transcription: Transcription
    public let cleanup: Cleanup
}

/// Structured reference material shared by prompts in a profile. Kept
/// separate from the instructions, including when it is sent to the model.
public struct ProfileReference: Codable, Equatable {
    public let vocabulary: [String]?
    public let abbreviations: [String: String]?
    public let additional_info: [String]?

    public init(vocabulary: [String]? = nil, abbreviations: [String: String]? = nil,
                additional_info: [String]? = nil) {
        self.vocabulary = vocabulary
        self.abbreviations = abbreviations
        self.additional_info = additional_info
    }

    public var isEmpty: Bool {
        (vocabulary?.isEmpty ?? true) &&
        (abbreviations?.isEmpty ?? true) &&
        (additional_info?.isEmpty ?? true)
    }
}

/// Each YAML file represents a profile. A profile without app names is shared.
public struct ProfileFile: Decodable, Equatable {
    public struct Prompt: Decodable, Equatable {
        public let description: String?
        public let system: String
        public let context: ContextPolicy?
    }
    public let version: Int
    public let applicationNames: [String]
    public let default_prompt: String?
    public let reference: ProfileReference?
    public let prompts: [String: Prompt]

    private enum CodingKeys: String, CodingKey {
        case version, app, default_prompt, reference, prompts
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        applicationNames = fields.contains(.app) ? try fields.decode(Applications.self, forKey: .app).names : []
        default_prompt = try fields.decodeIfPresent(String.self, forKey: .default_prompt)
        reference = try fields.decodeIfPresent(ProfileReference.self, forKey: .reference)
        prompts = try fields.decode([String: Prompt].self, forKey: .prompts)
    }

    private struct Applications: Decodable {
        let names: [String]

        init(from decoder: Decoder) throws {
            func invalid(_ reason: String) -> DecodingError {
                .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: reason))
            }
            if var list = try? decoder.unkeyedContainer() {
                guard !list.isAtEnd else { throw invalid("app list must contain at least one application name") }
                var names: [String] = []
                while !list.isAtEnd {
                    let position = list.currentIndex + 1
                    guard let name = try? list.decode(ApplicationName.self) else {
                        throw invalid("app entry \(position) must be an application name string")
                    }
                    names.append(name.value.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                self.names = names
            } else {
                let scalar = try decoder.singleValueContainer()
                guard let name = try? scalar.decode(ApplicationName.self) else {
                    throw invalid("app must be an application name string or a list of application names")
                }
                names = [name.value.trimmingCharacters(in: .whitespacesAndNewlines)]
            }
        }
    }

    // Yams decodes any scalar as String. Resolve its YAML type before accepting it as an app name.
    private struct ApplicationName: Decodable, ScalarConstructible {
        let value: String

        static func construct(from scalar: Node.Scalar) -> Self? {
            guard Resolver.default.resolveTag(of: .scalar(scalar)) == .str else { return nil }
            return Self(value: scalar.string)
        }

        init(from decoder: Decoder) throws {
            value = try decoder.singleValueContainer().decode(String.self)
        }

        private init(value: String) {
            self.value = value
        }
    }
}

public struct ProfileOption: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let description: String
    /// Nil means the option is shared across all applications.
    public let applicationLabel: String?
    /// Relative to the configured home, preserving the actual file extension.
    public let relativePath: String?
}

public struct Settings: Equatable {
    public let config: Configuration
    public let profiles: [String: ProfileFile]
    public let profilePaths: [String: String]
    public static let normalProfile = "normal"
    private static let builtInProfiles = [normalProfile]
    public static let dictationProfile = "general/dictation"

    /// Fall back to the built-in default when no explicit prompt is configured.
    public var defaultProfileID: String {
        config.cleanup.default_profile
            ?? (promptDefinition(for: Self.dictationProfile) == nil ? Self.normalProfile : Self.dictationProfile)
    }

    private func defaultFirst(_ ids: [String]) -> [String] {
        guard ids.contains(defaultProfileID) else { return ids }
        return [defaultProfileID] + ids.filter { $0 != defaultProfileID }
    }

    private func promptIDs(in profile: String) -> [String] {
        (profiles[profile]?.prompts.keys.sorted() ?? []).map { "\(profile)/\($0)" }
    }

    /// All named prompts for explicit choices from the idle menu.
    public var profileIDs: [String] {
        defaultFirst(Self.builtInProfiles + profiles.keys.sorted().flatMap { promptIDs(in: $0) })
    }

    /// While recording, show shared prompts and prompts for that source app.
    public func profileIDs(forApplication name: String?) -> [String] {
        let matched = matchedProfile(name)
        let visible = profiles.keys.sorted().filter { profiles[$0]?.applicationNames.isEmpty == true || $0 == matched }
        return defaultFirst(Self.builtInProfiles + visible.flatMap { promptIDs(in: $0) })
    }

    public func profileOption(for id: String) -> ProfileOption {
        let description: String
        let path: String?
        let applicationLabel: String?
        switch id {
        case Self.normalProfile:
            description = "Keep the original transcription."
            path = nil
            applicationLabel = nil
        default:
            let configured = promptDefinition(for: id)?.description?.trimmingCharacters(in: .whitespacesAndNewlines)
            description = configured.flatMap { $0.isEmpty ? nil : $0 } ?? "Custom cleanup prompt."
            let profileID = id.split(separator: "/").first.map(String.init)
            path = profileID.flatMap { profilePaths[$0] }
            applicationLabel = profileID.flatMap { profiles[$0]?.applicationNames }
                .flatMap { names in
                    guard !names.isEmpty else { return nil }
                    return names.joined(separator: ", ")
                }
        }
        return ProfileOption(id: id, name: Self.profileLabel(id), description: description,
                             applicationLabel: applicationLabel, relativePath: path)
    }

    public func prompt(for selection: String) -> String? {
        promptDefinition(for: selection)?.system
    }

    public func promptDefinition(for selection: String) -> ProfileFile.Prompt? {
        let parts = selection.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        return profiles[String(parts[0])]?.prompts[String(parts[1])]
    }

    /// Resolve the actual selected prompt's profile, not the frontmost app.
    /// Built-in modes without a named profile have no reference data.
    public func reference(for selection: String) -> ProfileReference? {
        let parts = selection.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let profile = profiles[String(parts[0])],
              profile.prompts[String(parts[1])] != nil,
              let reference = profile.reference, !reference.isEmpty else { return nil }
        return reference
    }

    private func matchedProfile(_ name: String?) -> String? {
        guard let name else { return nil }
        let key = Self.normalizedApplicationName(name)
        return profiles.first { _, profile in
            profile.applicationNames.contains { Self.normalizedApplicationName($0) == key }
        }?.key
    }

    public func profile(forApplication name: String?) -> String? {
        guard let id = matchedProfile(name), let choice = profiles[id]?.default_prompt else { return nil }
        return choice == Self.normalProfile ? choice : "\(id)/\(choice)"
    }

    static func normalizedApplicationName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func profileLabel(_ id: String) -> String {
        if id == normalProfile { return "No cleanup" }
        if id == dictationProfile { return "Default" }
        let name = id.split(separator: "/").last.map(String.init) ?? id
        return name.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }
}

public struct ConfigurationError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public struct ConfigurationStore {
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory
    }

    private static var overrideDirectory: URL? {
        guard let override = ProcessInfo.processInfo.environment["VOICEHATCH_CONFIG_DIR"],
              !override.isEmpty else { return nil }
        return URL(fileURLWithPath: override, isDirectory: true)
    }

    public static var defaultDirectory: URL {
        overrideDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("voicehatch", isDirectory: true)
    }

    public func load() throws -> Settings {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = try Self.defaultsDirectoryURL()
        try placeDefault(from: defaults.appendingPathComponent("config.yaml"), to: directory.appendingPathComponent("config.yaml"))
        let config: Configuration = try decode("config.yaml")
        let profileDirectory = directory.appendingPathComponent("profiles", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: profileDirectory.path) {
            try fm.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
            for source in try Self.defaultProfileURLs(in: defaults) {
                try placeDefault(from: source, to: profileDirectory.appendingPathComponent(source.lastPathComponent))
            }
        }
        return try readProfiles(for: config)
    }

    /// Read-only validation. Unlike load(), this never creates files.
    public func validateExisting() throws -> Settings {
        let config: Configuration = try decode("config.yaml")
        return try readProfiles(for: config)
    }

    private func readProfiles(for config: Configuration) throws -> Settings {
        let profileDirectory = directory.appendingPathComponent("profiles", isDirectory: true)
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: profileDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ConfigurationError("Missing profiles/ directory in \(directory.path)")
        }
        let files = try fm.contentsOfDirectory(at: profileDirectory, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { ["yaml", "yml"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var profiles: [String: ProfileFile] = [:]
        var paths: [String: String] = [:]
        for file in files {
            let id = file.deletingPathExtension().lastPathComponent
            guard profiles[id] == nil else { throw ConfigurationError("Duplicate profile filename: \(id)") }
            let path = "profiles/\(file.lastPathComponent)"
            let profile: ProfileFile = try decode(path)
            profiles[id] = profile
            paths[id] = path
        }
        return try Self.validate(config, profiles, profilePaths: paths)
    }

    /// Scaffold one valid profile without changing any existing profile or defaults.
    public func initializeProfile(named name: String, application: String? = nil) throws -> URL {
        guard name.range(of: "^[a-z0-9][a-z0-9_-]*\\z", options: .regularExpression) != nil else {
            throw ConfigurationError("Profile name must use lowercase letters, numbers, hyphens or underscores")
        }
        let fm = FileManager.default
        // Fresh installations can be initialized by the CLI; existing ones are read-only until validated.
        let existing = try fm.fileExists(atPath: directory.path) && !fm.contentsOfDirectory(atPath: directory.path).isEmpty
        let settings = try existing ? validateExisting() : load()
        guard !settings.profiles.keys.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw ConfigurationError("Profile already exists: \(name)")
        }
        let appLine = try application.map { try Yams.dump(object: ["app": $0]) } ?? ""
        let yaml = "version: 1\n" + appLine + """
        reference:
          vocabulary: []
          abbreviations: {}
          additional_info: []
        prompts:
          cleanup:
            description: Clean up dictated text.
            system: |
              Correct punctuation, grammar and obvious transcription errors.
              Preserve meaning and return only the cleaned text.
        """ + "\n"
        var profiles = settings.profiles
        profiles[name] = try YAMLDecoder().decode(ProfileFile.self, from: yaml)
        // Validate application uniqueness and all other cross-file constraints before writing.
        var paths = settings.profilePaths
        paths[name] = "profiles/\(name).yaml"
        _ = try Self.validate(settings.config, profiles, profilePaths: paths)
        let url = directory.appendingPathComponent("profiles/\(name).yaml")
        try Data(yaml.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    private func placeDefault(from source: URL, to destination: URL) throws {
        if !FileManager.default.fileExists(atPath: destination.path) {
            let data = try Data(contentsOf: source)
            try data.write(to: destination, options: .withoutOverwriting)
        }
    }

    private func decode<T: Decodable>(_ name: String) throws -> T {
        do {
            return try YAMLDecoder().decode(T.self, from: String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8))
        } catch DecodingError.dataCorrupted(let context) {
            throw ConfigurationError("\(name): \(context.debugDescription)")
        } catch { throw ConfigurationError("\(name): \(error.localizedDescription)") }
    }

    public static func validate(_ c: Configuration, _ profiles: [String: ProfileFile], profilePaths: [String: String] = [:]) throws -> Settings {
        func require(_ value: Bool, _ field: String) throws {
            if !value { throw ConfigurationError("Invalid \(field)") }
        }
        try require(c.version == 1, "config.yaml: version")
        _ = try Shortcut.parse(c.shortcut)
        try require(!c.recording.input_device.isEmpty, "recording.input_device")
        try require((1...3600).contains(c.recording.max_duration_seconds), "recording.max_duration_seconds")
        try require(c.transcription.engine == "fluidaudio", "transcription.engine")
        try require(c.transcription.model == "parakeet-eou", "transcription.model")
        try require(c.cleanup.provider == "ollama", "cleanup.provider")
        let url = URLComponents(string: c.cleanup.base_url)
        try require(url?.scheme == "http" && ["127.0.0.1", "localhost", "[::1]", "::1"].contains(url?.host ?? "") && url?.user == nil && url?.password == nil && url?.query == nil && url?.fragment == nil && (url?.path == "" || url?.path == "/"), "cleanup.base_url (use loopback HTTP)")
        try require(!c.cleanup.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "cleanup.model")
        try require((0...2).contains(c.cleanup.temperature), "cleanup.temperature")
        try require((1...600).contains(c.cleanup.timeout_seconds), "cleanup.timeout_seconds")
        var applicationProfiles: [String: String] = [:]
        for (id, profile) in profiles.sorted(by: { $0.key < $1.key }) {
            let filename = profilePaths[id] ?? "profiles/\(id).yaml"
            try require(!id.isEmpty && !id.contains("/"), "\(filename): profile name")
            try require(profile.version == 1, "\(filename): version")
            if profile.applicationNames.isEmpty {
                try require(profile.default_prompt == nil || profile.default_prompt == Settings.normalProfile,
                            "\(filename): shared profiles cannot auto-select a cleanup prompt")
            }
            for (index, app) in profile.applicationNames.enumerated() {
                let key = Settings.normalizedApplicationName(app)
                try require(!key.isEmpty, "\(filename): empty app name at entry \(index + 1)")
                if let previous = applicationProfiles[key] {
                    throw ConfigurationError("\(filename): duplicate application \(app) at entry \(index + 1) (already listed in \(previous))")
                }
                applicationProfiles[key] = filename
            }
            if let choice = profile.default_prompt {
                try require(choice == Settings.normalProfile || profile.prompts[choice] != nil,
                            "\(filename): unknown default_prompt \(choice)")
            }
            for (name, prompt) in profile.prompts {
                try require(name.lowercased() != Settings.normalProfile, "\(filename): normal is reserved")
                try require(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !name.contains("/"),
                            "\(filename): invalid prompt name")
                try require(!prompt.system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(filename): empty prompt \(name)")
                if let context = prompt.context {
                    try require(context.sources == [.slackThread], "\(filename): context.sources must be [slack_thread]")
                    try require((1...20).contains(context.max_messages), "\(filename): context.max_messages (1–20)")
                    try require((100...12000).contains(context.max_chars), "\(filename): context.max_chars (100–12000)")
                }
            }
        }
        let settings = Settings(config: c, profiles: profiles, profilePaths: profilePaths)
        if let defaultID = c.cleanup.default_profile {
            try require(settings.profileIDs(forApplication: nil).contains(defaultID),
                        "cleanup.default_profile must reference a shared prompt or built-in option")
        }
        return settings
    }

    private static let resourceBundleName = "VoiceHatch_VoiceHatchCore.bundle"

    private static func defaultsDirectoryURL() throws -> URL {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("Defaults", isDirectory: true))
            if let bundle = Bundle(url: resourceURL.appendingPathComponent(resourceBundleName)),
               let url = bundle.url(forResource: "Defaults", withExtension: nil) {
                candidates.append(url)
            }
        }
        if let executableDir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
            candidates.append(
                executableDir.deletingLastPathComponent()
                    .appendingPathComponent("Resources", isDirectory: true)
                    .appendingPathComponent("Defaults", isDirectory: true)
            )
            if let bundle = Bundle(url: executableDir.appendingPathComponent(resourceBundleName)),
               let url = bundle.url(forResource: "Defaults", withExtension: nil) {
                candidates.append(url)
            }
        }
        if let bundle = Bundle(url: Bundle.main.bundleURL.appendingPathComponent(resourceBundleName)),
           let url = bundle.url(forResource: "Defaults", withExtension: nil) {
            candidates.append(url)
        }
        for url in candidates {
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return url
            }
        }
        if let url = Bundle.module.url(forResource: "Defaults", withExtension: nil) {
            return url
        }
        throw ConfigurationError("Missing bundled default configuration files")
    }

    private static func defaultProfileURLs(in defaultsDirectory: URL) throws -> [URL] {
        let profilesDirectory = defaultsDirectory.appendingPathComponent("profiles", isDirectory: true)
        return try FileManager.default.contentsOfDirectory(at: profilesDirectory, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { ["yaml", "yml"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public static var defaultConfig: String {
        do {
            return try String(contentsOf: defaultsDirectoryURL().appendingPathComponent("config.yaml"), encoding: .utf8)
        } catch {
            fatalError("Unable to load bundled default config.yaml: \(error)")
        }
    }

    public static var defaultProfiles: [String: String] {
        do {
            let defaults = try defaultsDirectoryURL()
            var result: [String: String] = [:]
            for url in try defaultProfileURLs(in: defaults) {
                result[url.deletingPathExtension().lastPathComponent] = try String(contentsOf: url, encoding: .utf8)
            }
            return result
        } catch {
            fatalError("Unable to load bundled default profiles: \(error)")
        }
    }
}
