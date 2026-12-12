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
        public let system_prompt: String
    }
    public let version: Int
    public let shortcut: String
    public let recording: Recording
    public let transcription: Transcription
    public let cleanup: Cleanup
}

/// Structured reference vocabulary shared by prompts in a profile. Kept
/// separate from the instructions, including when it is sent to the model.
public struct ProfileReference: Codable, Equatable {
    public let vocabulary: [String: String]?

    public init(vocabulary: [String: String]? = nil) {
        self.vocabulary = vocabulary
    }

    public var isEmpty: Bool {
        vocabulary?.isEmpty ?? true
    }
}

/// Each YAML file represents a profile. A profile without apps is shared.
public struct ProfileFile: Decodable, Equatable {
    public struct Prompt: Decodable, Equatable {
        public let instructions: String
        public let context: ContextPolicy?
        public let isDefault: Bool

        private enum CodingKeys: String, CodingKey {
            case instructions, context
            case isDefault = "default"
        }

        public init(from decoder: Decoder) throws {
            let rawKeys = try decoder.container(keyedBy: DynamicKey.self)
            func invalid(_ reason: String) -> DecodingError {
                .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: reason))
            }
            if rawKeys.contains(DynamicKey(stringValue: "system")!) {
                throw invalid("system is not supported; use instructions instead")
            }
            if rawKeys.contains(DynamicKey(stringValue: "description")!) {
                throw invalid("description is not supported")
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            instructions = try fields.decode(String.self, forKey: .instructions)
            context = try fields.decodeIfPresent(ContextPolicy.self, forKey: .context)
            isDefault = try fields.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        }
    }
    public let version: Int
    public let applicationNames: [String]
    public let reference: ProfileReference?
    public let referenceExtends: [String]
    public let prompts: [String: Prompt]
    public let promptOrder: [String]

    /// For app-specific profiles, the prompt marked `default: true`, or the first prompt in YAML order.
    public var resolvedDefaultPrompt: String? {
        guard !applicationNames.isEmpty else { return nil }
        return promptOrder.first(where: { prompts[$0]?.isDefault == true }) ?? promptOrder.first
    }

    private enum CodingKeys: String, CodingKey {
        case version, apps, reference, prompts
    }

    private struct DynamicKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let rawKeys = try decoder.container(keyedBy: DynamicKey.self)
        func invalid(_ reason: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: reason))
        }
        if rawKeys.contains(DynamicKey(stringValue: "app")!) {
            throw invalid("app is not supported; use apps: [...]")
        }
        if rawKeys.contains(DynamicKey(stringValue: "default_prompt")!) {
            throw invalid("default_prompt is not supported; set default: true on a prompt instead")
        }
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        applicationNames = fields.contains(.apps) ? try fields.decode(Applications.self, forKey: .apps).names : []
        if let block = try fields.decodeIfPresent(ReferenceBlock.self, forKey: .reference) {
            reference = block.reference
            referenceExtends = block.extends
        } else {
            reference = nil
            referenceExtends = []
        }
        let promptsContainer = try fields.nestedContainer(keyedBy: DynamicKey.self, forKey: .prompts)
        var order: [String] = []
        var decodedPrompts: [String: Prompt] = [:]
        for key in promptsContainer.allKeys {
            order.append(key.stringValue)
            decodedPrompts[key.stringValue] = try promptsContainer.decode(Prompt.self, forKey: key)
        }
        promptOrder = order
        prompts = decodedPrompts
    }

    private struct ReferenceBlock: Decodable {
        let extends: [String]
        let reference: ProfileReference

        private enum CodingKeys: String, CodingKey {
            case extends, vocabulary
        }

        init(from decoder: Decoder) throws {
            let rawKeys = try decoder.container(keyedBy: DynamicKey.self)
            func invalid(_ reason: String) -> DecodingError {
                .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: reason))
            }
            if rawKeys.contains(DynamicKey(stringValue: "abbreviations")!) {
                throw invalid("reference.abbreviations is not supported; put terms and expansions in reference.vocabulary")
            }
            if rawKeys.contains(DynamicKey(stringValue: "additional_info")!) {
                throw invalid("reference.additional_info is not supported; put term details in reference.vocabulary or rules in the system prompt")
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            extends = fields.contains(.extends) ? try fields.decode(ReferenceExtends.self, forKey: .extends).names : []
            let vocabulary: [String: String]?
            if fields.contains(.vocabulary) {
                let vocabContainer = try fields.nestedContainer(keyedBy: DynamicKey.self, forKey: .vocabulary)
                var decoded: [String: String] = [:]
                for key in vocabContainer.allKeys {
                    let term = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !term.isEmpty else {
                        throw invalid("reference.vocabulary contains an empty term")
                    }
                    if try vocabContainer.decodeNil(forKey: key) {
                        decoded[term] = ""
                    } else if let value = try? vocabContainer.decode(ApplicationName.self, forKey: key) {
                        decoded[term] = value.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        throw invalid("reference.vocabulary entry \(term) must be empty or a string")
                    }
                }
                vocabulary = decoded
            } else {
                vocabulary = nil
            }
            reference = ProfileReference(vocabulary: vocabulary)
        }
    }

    private struct ReferenceExtends: Decodable {
        let names: [String]

        init(from decoder: Decoder) throws {
            func invalid(_ reason: String) -> DecodingError {
                .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: reason))
            }
            if var list = try? decoder.unkeyedContainer() {
                guard !list.isAtEnd else { throw invalid("reference.extends list must contain at least one profile name") }
                var names: [String] = []
                while !list.isAtEnd {
                    let position = list.currentIndex + 1
                    guard let name = try? list.decode(ApplicationName.self) else {
                        throw invalid("reference.extends entry \(position) must be a profile name string")
                    }
                    names.append(name.value.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                self.names = names
            } else {
                let scalar = try decoder.singleValueContainer()
                guard let name = try? scalar.decode(ApplicationName.self) else {
                    throw invalid("reference.extends must be a profile name string or a list of profile names")
                }
                names = [name.value.trimmingCharacters(in: .whitespacesAndNewlines)]
            }
        }
    }

    private struct Applications: Decodable {
        let names: [String]

        init(from decoder: Decoder) throws {
            func invalid(_ reason: String) -> DecodingError {
                .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: reason))
            }
            guard var list = try? decoder.unkeyedContainer() else {
                throw invalid("apps must be a list of application names")
            }
            guard !list.isAtEnd else { throw invalid("apps list must contain at least one application name") }
            var names: [String] = []
            while !list.isAtEnd {
                let position = list.currentIndex + 1
                guard let name = try? list.decode(ApplicationName.self) else {
                    throw invalid("apps entry \(position) must be an application name string")
                }
                names.append(name.value.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            self.names = names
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
    /// Nil means the option is shared across all applications.
    public let applicationLabel: String?
    /// Relative to the configured home, preserving the actual file extension.
    public let relativePath: String?
}

public struct Settings: Equatable {
    public let config: Configuration
    public let profiles: [String: ProfileFile]
    public let profilePaths: [String: String]
    public let resolvedPrompts: [String: String]
    public let resolvedReferences: [String: ProfileReference]
    public static let normalProfile = "normal"
    private static let builtInProfiles = [normalProfile]
    public static let defaultProfile = "general/default"

    /// Fall back to the built-in default when no explicit prompt is configured.
    public var defaultProfileID: String {
        config.cleanup.default_profile
            ?? (promptDefinition(for: Self.defaultProfile) == nil ? Self.normalProfile : Self.defaultProfile)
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
        let path: String?
        let applicationLabel: String?
        switch id {
        case Self.normalProfile:
            path = nil
            applicationLabel = nil
        default:
            let profileID = id.split(separator: "/").first.map(String.init)
            path = profileID.flatMap { profilePaths[$0] }
            applicationLabel = profileID.flatMap { profiles[$0]?.applicationNames }
                .flatMap { names in
                    guard !names.isEmpty else { return nil }
                    return names.joined(separator: ", ")
                }
        }
        return ProfileOption(id: id, name: Self.profileLabel(id),
                             applicationLabel: applicationLabel, relativePath: path)
    }

    public func prompt(for selection: String) -> String? {
        resolvedPrompts[selection] ?? promptDefinition(for: selection)?.instructions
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
        guard parts.count == 2 else { return nil }
        let profileID = String(parts[0])
        guard profiles[profileID]?.prompts[String(parts[1])] != nil else { return nil }
        return resolvedReferences[profileID]
    }

    private func matchedProfile(_ name: String?) -> String? {
        guard let name else { return nil }
        let key = Self.normalizedApplicationName(name)
        return profiles.first { _, profile in
            profile.applicationNames.contains { Self.normalizedApplicationName($0) == key }
        }?.key
    }

    public func profile(forApplication name: String?) -> String? {
        guard let id = matchedProfile(name), let choice = profiles[id]?.resolvedDefaultPrompt else { return nil }
        return "\(id)/\(choice)"
    }

    static func normalizedApplicationName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func profileLabel(_ id: String) -> String {
        if id == normalProfile { return "No cleanup" }
        if id == defaultProfile { return "Default" }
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
        let appLine = try application.map { try Yams.dump(object: ["apps": [$0]]) } ?? ""
        let templateURL = try Self.defaultsDirectoryURL().appendingPathComponent("profile-template.yaml")
        let template = try String(contentsOf: templateURL, encoding: .utf8)
        let yaml = "version: 1\n" + appLine + template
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
        try require(!c.cleanup.system_prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "cleanup.system_prompt")
        var applicationProfiles: [String: String] = [:]
        for (id, profile) in profiles.sorted(by: { $0.key < $1.key }) {
            let filename = profilePaths[id] ?? "profiles/\(id).yaml"
            try require(!id.isEmpty && !id.contains("/"), "\(filename): profile name")
            try require(profile.version == 1, "\(filename): version")
            let defaultPrompts = profile.promptOrder.filter { profile.prompts[$0]?.isDefault == true }
            if profile.applicationNames.isEmpty {
                try require(defaultPrompts.isEmpty,
                            "\(filename): shared profiles cannot set default: true")
            } else {
                try require(defaultPrompts.count <= 1,
                            "\(filename): only one prompt may set default: true")
            }
            for (index, app) in profile.applicationNames.enumerated() {
                let key = Settings.normalizedApplicationName(app)
                try require(!key.isEmpty, "\(filename): empty app name at entry \(index + 1)")
                if let previous = applicationProfiles[key] {
                    throw ConfigurationError("\(filename): duplicate application \(app) at entry \(index + 1) (already listed in \(previous))")
                }
                applicationProfiles[key] = filename
            }
            for (name, prompt) in profile.prompts {
                try require(name.lowercased() != Settings.normalProfile, "\(filename): normal is reserved")
                try require(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !name.contains("/"),
                            "\(filename): invalid prompt name")
                try require(!prompt.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(filename): empty prompt \(name)")
                if let context = prompt.context {
                    try require(context.sources == [.slackThread], "\(filename): context.sources must be [slack_thread]")
                    try require((1...20).contains(context.max_messages), "\(filename): context.max_messages (1–20)")
                    try require((100...12000).contains(context.max_chars), "\(filename): context.max_chars (100–12000)")
                }
            }
        }
        let resolvedPrompts = try resolvePrompts(profiles, profilePaths: profilePaths)
        let resolvedReferences = try resolveReferences(profiles, profilePaths: profilePaths)
        let settings = Settings(
            config: c,
            profiles: profiles,
            profilePaths: profilePaths,
            resolvedPrompts: resolvedPrompts,
            resolvedReferences: resolvedReferences
        )
        if let defaultID = c.cleanup.default_profile {
            try require(settings.profileIDs(forApplication: nil).contains(defaultID),
                        "cleanup.default_profile must reference a shared prompt or built-in option")
        }
        return settings
    }

    private static let maxPromptExpansionDepth = 8
    private static let maxExpandedPromptLength = 65_536

    private static func resolvePrompts(_ profiles: [String: ProfileFile], profilePaths: [String: String]) throws -> [String: String] {
        var resolved: [String: String] = [:]

        func filename(for profileID: String) -> String {
            profilePaths[profileID] ?? "profiles/\(profileID).yaml"
        }

        func expand(_ promptID: String, visiting: [String]) throws -> String {
            if let cached = resolved[promptID] { return cached }
            let parts = promptID.split(separator: "/", omittingEmptySubsequences: false)
            let profileID = String(parts[0])
            let promptName = String(parts[1])
            let raw = profiles[profileID]!.prompts[promptName]!.instructions
            let file = filename(for: profileID)

            var output = ""
            var index = raw.startIndex
            while index < raw.endIndex {
                // Escaped prompt template: \${profile/prompt} -> literal ${profile/prompt}
                if raw[index] == "\\",
                   let dollar = raw.index(index, offsetBy: 1, limitedBy: raw.endIndex), dollar < raw.endIndex,
                   let match = parsePromptPlaceholder(in: raw, startingAt: dollar) {
                    output += "${\(match.token)}"
                    index = match.endIndex
                    continue
                }
                if let match = parsePromptPlaceholder(in: raw, startingAt: index) {
                    let targetID = match.token
                    let targetParts = targetID.split(separator: "/", omittingEmptySubsequences: false)
                    guard targetParts.count == 2, !targetParts[0].isEmpty, !targetParts[1].isEmpty else {
                        throw ConfigurationError("\(file): invalid prompt reference ${\("\(targetID)")} in prompt \(promptName)")
                    }
                    let targetProfile = String(targetParts[0])
                    let targetPrompt = String(targetParts[1])
                    guard profiles[targetProfile]?.prompts[targetPrompt] != nil else {
                        throw ConfigurationError("\(file): unknown prompt reference ${\("\(targetID)")} in prompt \(promptName)")
                    }
                    if let cycleStart = visiting.firstIndex(of: targetID) {
                        let cycle = (visiting[cycleStart...] + [targetID]).joined(separator: " -> ")
                        throw ConfigurationError("\(file): circular prompt reference (\(cycle))")
                    }
                    if visiting.count >= maxPromptExpansionDepth {
                        throw ConfigurationError("\(file): prompt reference nesting exceeds limit (\(maxPromptExpansionDepth)) in prompt \(promptName)")
                    }
                    var expanded = try expand(targetID, visiting: visiting + [targetID])
                    while expanded.last == "\n" || expanded.last == "\r" {
                        expanded.removeLast()
                    }
                    output += expanded
                    if output.count > maxExpandedPromptLength {
                        throw ConfigurationError("\(file): expanded prompt \(promptName) exceeds maximum size")
                    }
                    index = match.endIndex
                    continue
                }
                output.append(raw[index])
                if output.count > maxExpandedPromptLength {
                    throw ConfigurationError("\(file): expanded prompt \(promptName) exceeds maximum size")
                }
                index = raw.index(after: index)
            }
            guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ConfigurationError("\(file): empty prompt \(promptName)")
            }
            resolved[promptID] = output
            return output
        }

        for (profileID, profile) in profiles.sorted(by: { $0.key < $1.key }) {
            for promptName in profile.prompts.keys.sorted() {
                _ = try expand("\(profileID)/\(promptName)", visiting: ["\(profileID)/\(promptName)"])
            }
        }
        return resolved
    }

    /// Matches explicit two-part prompt references `${profile/prompt}` (contains `/`, no whitespace or braces).
    private static func parsePromptPlaceholder(in text: String, startingAt start: String.Index) -> (token: String, endIndex: String.Index)? {
        guard text[start] == "$",
              let openBrace = text.index(start, offsetBy: 1, limitedBy: text.endIndex), openBrace < text.endIndex,
              text[openBrace] == "{" else { return nil }
        var cursor = text.index(after: openBrace)
        let contentStart = cursor
        var hasSlash = false
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "}" {
                guard hasSlash else { return nil }
                return (String(text[contentStart..<cursor]), text.index(after: cursor))
            }
            if ch == "{" || ch.isWhitespace { return nil }
            if ch == "/" { hasSlash = true }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func resolveReferences(_ profiles: [String: ProfileFile], profilePaths: [String: String]) throws -> [String: ProfileReference] {
        var resolved: [String: ProfileReference] = [:]

        func filename(for profileID: String) -> String {
            profilePaths[profileID] ?? "profiles/\(profileID).yaml"
        }

        func collect(profileID: String, visiting: [String], visited: inout Set<String>,
                     vocabulary: inout [String: String]) throws {
            let file = filename(for: profileID)
            guard let profile = profiles[profileID] else { return }
            for parentID in profile.referenceExtends {
                guard !parentID.isEmpty else {
                    throw ConfigurationError("\(file): empty profile name in reference.extends")
                }
                guard profiles[parentID] != nil else {
                    throw ConfigurationError("\(file): unknown profile \(parentID) in reference.extends")
                }
                if let cycleStart = visiting.firstIndex(of: parentID) {
                    let cycle = (visiting[cycleStart...] + [parentID]).joined(separator: " -> ")
                    throw ConfigurationError("\(file): circular reference.extends (\(cycle))")
                }
                if !visited.contains(parentID) {
                    try collect(
                        profileID: parentID,
                        visiting: visiting + [parentID],
                        visited: &visited,
                        vocabulary: &vocabulary
                    )
                }
            }
            visited.insert(profileID)
            guard let ref = profile.reference else { return }
            for (term, detail) in ref.vocabulary ?? [:] {
                vocabulary[term] = detail
            }
        }

        for profileID in profiles.keys.sorted() {
            var visited: Set<String> = []
            var vocabulary: [String: String] = [:]
            try collect(
                profileID: profileID,
                visiting: [profileID],
                visited: &visited,
                vocabulary: &vocabulary
            )
            let merged = ProfileReference(vocabulary: vocabulary.isEmpty ? nil : vocabulary)
            if !merged.isEmpty {
                resolved[profileID] = merged
            }
        }
        return resolved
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
