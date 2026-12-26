import Darwin
import Foundation
import Security

public enum EndpointID: String, CaseIterable, Codable, Sendable {
  case dgx, publicCN, publicGlobal, custom

  public func url(custom: String = "") -> URL? {
    switch self {
    case .dgx: return URL(string: "https://spark-a321.tail623d86.ts.net/v1")
    case .publicCN: return URL(string: "https://api.btml.online/v1")
    case .publicGlobal: return URL(string: "https://gerymk.uk/v1")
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

public struct DGXModel: Identifiable, Sendable {
  public enum Group: String, Sendable {
    case resident = "常驻主力"
    case medical = "按需唤醒独立节点，预计约 5 秒"
    case alternate = "按需切模，会暂替 Spark 主力"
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
    DGXModel("qwen", .resident, ["off", "low", "high", "xhigh"]),
    DGXModel("deepseek", .resident, ["none", "low", "high", "max"]),
    DGXModel("lingsante", .medical, ["low", "medium", "high"], "medium"),
    DGXModel("deepseek-x", .alternate, ["none", "low", "high", "max"]),
    DGXModel("glm", .alternate, ["low", "high", "max"]),
    DGXModel("glm:fast", .alternate, [], nil),
    DGXModel("inkling", .alternate, ["minimal", "low", "medium", "high", "xhigh"]),
  ]
  public static func find(_ id: String) -> Self? { all.first { $0.id == id } }
}

public struct LLMPreset: Sendable, Equatable {
  public var name: String, baseURL: URL, model: String
  public init(name: String, baseURL: URL, model: String) {
    self.name = name
    self.baseURL = baseURL
    self.model = model
  }
  public static let dgx = Self(name: "DGX 集群", baseURL: EndpointID.dgx.url()!, model: "qwen")
  public static let builtins = [
    dgx,
    Self(name: "国内公网备用", baseURL: EndpointID.publicCN.url()!, model: "qwen"),
    Self(name: "境外公网备用", baseURL: EndpointID.publicGlobal.url()!, model: "qwen"),
  ]
}

/// A client carries one immutable policy through both rounds and all retries.
/// Explicit policy > user effort for this model > endpoint default.
public struct AIBatchPolicy: Sendable {
  public enum Effort: String, Sendable { case automatic, none, low, high, xhigh }
  public let effort: Effort
  public let concurrency: Int?
  public let batchSize: Int?

  public init(effort: Effort = .automatic, concurrency: Int? = nil, batchSize: Int? = nil) {
    self.effort = effort
    self.concurrency = concurrency
    self.batchSize = batchSize
  }

  func resolvedEffort(for preset: LLMPreset, user: String?) -> String? {
    guard ["qwen", "deepseek"].contains(preset.model) else { return user }
    let fallback = preset.model == "qwen" && preset.baseURL == LLMPreset.dgx.baseURL
      ? "none" : "low"
    let level = effort == .automatic ? user ?? fallback : effort.rawValue
    if level == "off" { return "none" }
    if preset.model == "deepseek", level == "xhigh" { return "max" }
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
  private let environment: String?
  private let lookup: @Sendable (String) throws -> String?
  public init() {
    file = URL.homeDirectory.appending(path: ".omp/agent/.env")
    environment = ProcessInfo.processInfo.environment["DGX_HOME_API_KEY"]
    lookup = { try Self.readKey($0) }
  }
  init(file: URL, environment: String?, lookup: @escaping @Sendable (String) throws -> String?) {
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
  public func resolve(_ endpoint: EndpointID = .dgx, custom: String = "") -> Credential {
    let missing = Credential(source: .missing, key: "")
    guard let account = endpoint.account(custom: custom) else { return missing }
    do {
      if let value = try lookup(account) {
        return Credential(source: .keychainOverride, key: try Self.clean(value))
      }
      guard endpoint == .dgx else { return missing }
      let value = try Self.clean(environment ?? "")
      if !value.isEmpty { return Credential(source: .environment, key: value) }
      let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
      if fd < 0 && errno == ENOENT { return missing }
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
          lhs == ["DGX_HOME_API_KEY"] || lhs == ["export", "DGX_HOME_API_KEY"]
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
      guard let key = found.first, !key.isEmpty else { return missing }
      return Credential(source: .envFile, key: key)
    } catch { return Credential(source: .permissionError, key: "") }
  }
}
