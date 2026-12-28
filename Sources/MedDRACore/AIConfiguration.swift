import Darwin
import Foundation
import Security

public enum EndpointID: String, CaseIterable, Codable, Sendable {
  case cms
  #if INTERNAL_DGX
  case dgx
  #endif
  case custom

  public var title: String {
    switch self {
    case .cms: return "CMS 网关（默认 · GLM-5.3 Flash）"
    #if INTERNAL_DGX
    case .dgx: return "DGX 集群（内网 · DeepSeek Low）"
    #endif
    case .custom: return "通用可配置网关"
    }
  }

  public func url(custom: String = "") -> URL? {
    switch self {
    #if INTERNAL_DGX
    case .dgx:
      return EndpointID.custom.url(custom: ProcessInfo.processInfo.environment["MEDDRA_INTERNAL_BASE_URL"] ?? "")
    #endif
    case .cms: return URL(string: "https://new-api.mediportal.com.cn/v1")
    case .custom:
      guard var c = URLComponents(string: custom.trimmingCharacters(in: .whitespacesAndNewlines)),
        c.scheme?.lowercased() == "https", let host = c.host, !host.isEmpty,
        c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
        !c.path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." })
      else { return nil }
      c.scheme = "https"
      c.host = host.lowercased()
      if c.port == 443 { c.port = nil }
      while c.percentEncodedPath.hasSuffix("/") { c.percentEncodedPath.removeLast() }
      return c.url
    }
  }
  public func account(custom: String = "") -> String? {
    self == .custom ? url(custom: custom).map { "custom:" + $0.absoluteString } : rawValue
  }
}

#if INTERNAL_DGX
public struct DGXModel: Identifiable, Sendable {
  public enum Group: String, Sendable {
    case resident = "常驻主力"
    case medical = "按需唤醒独立节点，预计约 5 秒"
    case alternate = "按需切模，将暂时替换当前主力模型"
  }
  public let id: String, group: Group, efforts: [String], defaultEffort: String?
  public var isAlwaysResident: Bool { group == .resident }
  private init(_ id: String, _ group: Group, _ efforts: [String], _ initial: String? = "high") {
    self.id = id
    self.group = group
    self.efforts = efforts
    defaultEffort = initial
  }
  public static let all = [
    DGXModel("qwen", .resident, ["none", "low", "medium", "high", "xhigh"], "low"),
    DGXModel("deepseek", .resident, ["none", "low", "medium", "high", "xhigh"], "low"),
    DGXModel("lingsante", .medical, ["low", "medium", "high"], "medium"),
    DGXModel("deepseek-x", .alternate, ["none", "low", "medium", "high", "xhigh"], "low"),
    DGXModel("glm", .alternate, ["low", "high", "max"]),
    DGXModel("glm:fast", .alternate, [], nil),
    DGXModel("inkling", .alternate, ["minimal", "low", "medium", "high", "xhigh"]),
  ]
  public static func find(_ id: String) -> Self? { all.first { $0.id == id } }
}
#endif

public struct LLMPreset: Sendable, Equatable {
  public var name: String, baseURL: URL, model: String
  public init(name: String, baseURL: URL, model: String) {
    self.name = name
    self.baseURL = baseURL
    self.model = model
  }
  public static let cmsModel = "glm-5.3-flash"
  public static let cmsEfforts = ["low", "medium", "high"]
  public static let customEfforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
  public static let cms = Self(name: "CMS 网关", baseURL: EndpointID.cms.url()!, model: cmsModel)
  #if INTERNAL_DGX
  public static var dgx: Self {
    Self(name: "DGX 集群", baseURL: EndpointID.dgx.url() ?? URL(fileURLWithPath: "/"), model: "deepseek")
  }
  public static let builtins = [cms, dgx]
  #else
  public static let builtins = [cms]
  #endif

  // Match the host too, so a custom URL cannot bypass the gateway's allowlist.
  var isCMS: Bool {
    baseURL.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == Self.cms.baseURL.host
  }
  var usesFlash: Bool { model == Self.cmsModel }
  public static func cmsEffort(_ value: String?) -> String {
    switch value {
    case "high", "max", "xhigh": return "high"
    case "medium": return "medium"
    default: return "low"
    }
  }
}

/// A client carries one immutable policy through both rounds and all retries.
/// Explicit policy > user effort for this model > endpoint default.
public struct AIBatchPolicy: Sendable {
  public enum Effort: String, Sendable { case automatic, none, low, medium, high, xhigh }
  public let effort: Effort
  public let concurrency: Int?
  public let batchSize: Int?

  public init(effort: Effort = .automatic, concurrency: Int? = nil, batchSize: Int? = nil) {
    self.effort = effort
    self.concurrency = concurrency
    self.batchSize = batchSize
  }

  func resolvedEffort(for preset: LLMPreset, user: String?) -> String? {
    let level = effort == .automatic ? user ?? "low" : effort.rawValue
    if preset.usesFlash { return LLMPreset.cmsEffort(level) }
    guard ["qwen", "deepseek", "deepseek-x"].contains(preset.model) else { return user }
    if level == "off" { return "none" }
    if preset.model.hasPrefix("deepseek"), level == "xhigh" { return "max" }
    return level
  }
}

public enum CredentialSource: Sendable {
  case keychainOverride, environment, envFile, missing, permissionError
}
public struct Credential: Sendable, CustomStringConvertible {
  public let source: CredentialSource
  package let key: String
  public var description: String { String(describing: source) }
  public var available: Bool { !key.isEmpty }
}
public struct CredentialResolver: Sendable {
  private static let service = "com.meddrabrowser.ai"
  private let file: URL
  private let environment: [String: String]
  private let lookup: @Sendable (String) throws -> String?
  public init() {
    file = URL.homeDirectory.appending(path: ".omp/agent/.env")
    var variables = ["CMS_SMK_API_KEY"]
    #if INTERNAL_DGX
    variables.append("DGX_HOME_API_KEY")
    #endif
    environment = ProcessInfo.processInfo.environment.filter { variables.contains($0.key) }
    lookup = { try Self.readKey($0) }
  }
  init(file: URL, environment: [String: String], lookup: @escaping @Sendable (String) throws -> String?) {
    self.file = file
    self.environment = environment
    self.lookup = lookup
  }
  private static func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }
  private static func readKey(_ account: String) throws -> String? {
    var q = query(account)
    var result: CFTypeRef?
    q[kSecReturnData as String] = true
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data,
      let value = String(data: data, encoding: .utf8)
    else { throw LLMClient.Failure.permission }
    return value
  }
  public func setOverride(_ key: String?, for endpoint: EndpointID, custom: String = "") throws {
    guard let account = endpoint.account(custom: custom) else { throw LLMClient.Failure.invalidURL }
    var q = Self.query(account)
    if let key {
      let value = try Self.clean(key)
      guard !value.isEmpty else { throw LLMClient.Failure.unavailable }
      let attr = [kSecValueData as String: Data(value.utf8)]
      var status = SecItemUpdate(q as CFDictionary, attr as CFDictionary)
      if status == errSecItemNotFound {
        q[kSecValueData as String] = attr[kSecValueData as String]
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        status = SecItemAdd(q as CFDictionary, nil)
      }
      guard status == errSecSuccess else { throw LLMClient.Failure.permission }
    } else {
      let status = SecItemDelete(q as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw LLMClient.Failure.permission
      }
    }
  }
  private static func clean(_ text: String) throws -> String {
    let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard v.utf8.allSatisfy({ (33...126).contains($0) }) else { throw LLMClient.Failure.permission }
    return v
  }
  public func resolve(_ endpoint: EndpointID = .cms, custom: String = "") -> Credential {
    let missing = Credential(source: .missing, key: "")
    guard let account = endpoint.account(custom: custom) else { return missing }
    do {
      if let value = try lookup(account), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return Credential(source: .keychainOverride, key: try Self.clean(value))
      }
      guard endpoint != .custom else { return missing }
      #if INTERNAL_DGX
      let variable = endpoint == .cms ? "CMS_SMK_API_KEY" : "DGX_HOME_API_KEY"
      #else
      let variable = "CMS_SMK_API_KEY"
      #endif
      let value = try Self.clean(environment[variable] ?? "")
      if !value.isEmpty { return Credential(source: .environment, key: value) }
      if let key = try Self.readEnv(file, variable: variable) {
        return Credential(source: .envFile, key: key)
      }
      return missing
    } catch { return Credential(source: .permissionError, key: "") }
  }

  private static func readEnv(_ file: URL, variable: String) throws -> String? {
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    if fd < 0 && errno == ENOENT { return nil }
    guard fd >= 0 else { throw LLMClient.Failure.permission }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid(),
      [0o400, 0o600].contains(s.st_mode & 0o7777), s.st_size <= 65536
    else { throw LLMClient.Failure.permission }
    let data = try handle.read(upToCount: 65537) ?? Data()
    guard data.count <= 65536,
      let text = String(data: data, encoding: .utf8)
    else { throw LLMClient.Failure.permission }
    var found = Set<String>()
    for line in text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")).split(
      whereSeparator: \.isNewline)
    {
      let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let lhs = parts[0].split(whereSeparator: \.isWhitespace)
      guard parts.count == 2,
        lhs == [Substring(variable)] || lhs == ["export", Substring(variable)]
      else { continue }
      var raw = parts[1].trimmingCharacters(in: .whitespaces)
      if let quote = raw.first, quote == "'" || quote == "\"" {
        guard let end = raw.dropFirst().firstIndex(of: quote) else {
          throw LLMClient.Failure.permission
        }
        let tail = raw[raw.index(after: end)...].trimmingCharacters(in: .whitespaces)
        guard tail.isEmpty || tail.hasPrefix("#") else { throw LLMClient.Failure.permission }
        raw = String(raw[..<end].dropFirst())
      } else {
        raw = raw.replacingOccurrences(of: #"\s+#.*$"#, with: "", options: .regularExpression)
        guard !raw.contains("'"), !raw.contains("\"") else { throw LLMClient.Failure.permission }
      }
      found.insert(try Self.clean(raw))
    }
    guard found.count <= 1 else { throw LLMClient.Failure.permission }
    return found.first.flatMap { $0.isEmpty ? nil : $0 }
  }
}
