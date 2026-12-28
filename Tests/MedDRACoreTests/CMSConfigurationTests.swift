import XCTest
@testable import MedDRAApp
@testable import MedDRACore

final class CMSConfigurationTests: XCTestCase {
  @MainActor func testPresetDefaultsMigrationAndSwitching() throws {
    #if INTERNAL_DGX
    XCTAssertEqual(EndpointID.allCases, [.cms, .dgx, .custom])
    XCTAssertEqual(LLMPreset.builtins, [.cms, .dgx])
    #else
    XCTAssertEqual(EndpointID.allCases, [.cms, .custom])
    XCTAssertEqual(EndpointID.allCases.map(\.title), ["CMS 网关（默认 · GLM-5.3 Flash）", "通用可配置网关"])
    XCTAssertEqual(LLMPreset.builtins, [.cms])
    #endif
    XCTAssertEqual(LLMPreset.cms.baseURL.absoluteString, "https://new-api.mediportal.com.cn/v1")

    for endpoint in ["publicCN", "publicGlobal", "unknown", "cms", "dgx"] {
      let data = try JSONSerialization.data(withJSONObject: [
        "endpointID": endpoint, "modelID": "qwen", "enableFastTriage": true,
        "inspectorWidth": 415, "customModel": "saved-model", "aiEnabledExplicit": false,
        "effortByModel": ["qwen": "off", "deepseek": "max", LLMPreset.cmsModel: "none"]
      ])
      let prefs = try JSONDecoder().decode(StoredPreferences.self, from: data)
      #if INTERNAL_DGX
      XCTAssertEqual(prefs.endpointID, endpoint == "dgx" ? .dgx : .cms)
      XCTAssertEqual(prefs.modelID, endpoint == "dgx" ? "qwen" : "glm-5.3-flash")
      #else
      XCTAssertEqual(prefs.endpointID, .cms)
      XCTAssertEqual(prefs.modelID, LLMPreset.cmsModel)
      XCTAssertFalse(String(decoding: try JSONEncoder().encode(prefs), as: UTF8.self).contains("enableFastTriage"))
      #endif
      XCTAssertEqual(prefs.inspectorWidth, 415)
      XCTAssertEqual(prefs.customModel, "saved-model")
      XCTAssertEqual(prefs.aiEnabledExplicit, false)
      XCTAssertEqual(prefs.effortByModel["qwen"], "none")
      XCTAssertEqual(prefs.effortByModel["deepseek"], "xhigh")
      XCTAssertEqual(prefs.effortByModel[LLMPreset.cmsModel], "low")
    }
    let root = CodingEngineTests().root()
    defer { try? FileManager.default.removeItem(at: root) }
    let app = AppState(prefsStore: .init(ephemeral: true), cache: root)
    #if INTERNAL_DGX
    app.modelID = "deepseek"
    #endif
    XCTAssertEqual(app.modelID, "glm-5.3-flash")
    XCTAssertEqual(app.aiClient.preset, .cms)
    #if INTERNAL_DGX
    app.endpointID = .dgx
    XCTAssertEqual(app.modelID, "deepseek")
    app.modelID = "qwen"
    app.endpointID = .cms
    XCTAssertEqual(app.currentAIPreset, .cms)
    app.endpointID = .dgx
    XCTAssertEqual(app.modelID, "qwen")
    #endif
    app.endpointID = .custom
    app.aiCustomURL = "https://other.invalid/v1"
    app.aiCustomModel = "a-local-model"
    XCTAssertEqual(app.currentAIPreset.model, "a-local-model")
  }

  func testCredentialPriorityAndEndpointIsolation() throws {
    let root = CodingEngineTests().root()
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let file = root.appending(path: ".env")
    var cases = [(EndpointID.cms, "CMS_SMK_API_KEY", EndpointID.custom)]
    #if INTERNAL_DGX
    cases.append((.dgx, "DGX_HOME_API_KEY", .cms))
    #endif
    for (endpoint, variable, other) in cases {
      let values = (0..<3).map { _ in UUID().uuidString }
      func resolver(_ env: [String:String] = [:], keychain: Bool = false) -> CredentialResolver {
        CredentialResolver(file: file, environment: env) {
          keychain && $0 == endpoint.rawValue ? values[0] : nil
        }
      }
      XCTAssertEqual(resolver().resolve(endpoint).source, .missing)
      try Data("\(variable)=\(values[2])".utf8).write(to: file)
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
      XCTAssertEqual(resolver().resolve(endpoint).source, .envFile)
      XCTAssertTrue(resolver().resolve(endpoint).key == values[2])
      let env = [variable: values[1]]
      XCTAssertEqual(resolver(env).resolve(endpoint).source, .environment)
      XCTAssertTrue(resolver(env).resolve(endpoint).key == values[1])
      let manual = resolver(env, keychain: true)
      XCTAssertTrue(manual.resolve(endpoint).key == values[0])
      XCTAssertEqual(manual.resolve(endpoint).source, .keychainOverride)
      XCTAssertFalse(manual.resolve(other).available)
      XCTAssertFalse(manual.resolve(.custom, custom: "https://other.invalid/v1").available)
      XCTAssertFalse(manual.resolve(endpoint).description.contains(values[0]))
      try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
      XCTAssertEqual(resolver().resolve(endpoint).source, .permissionError)
      try fm.removeItem(at: file)
    }
  }

  func testSharedDictionaryFallbackOrderAndNoSourceWrites() throws {
    let base = "/Users/Shared/PersonalAppData/MedDRA"
    XCTAssertEqual(DictionaryDiscovery.sharedRoots.map(\.path), [base + "/dictionaries", base + "/data", base])
    let root = CodingEngineTests().root()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let explicit = root.appending(path: "personal"), shared = root.appending(path: "shared")
    let fallback = [shared.appending(path: "dictionaries"), shared.appending(path: "data"), shared]
    let fixture = HierarchySMQTests()
    let chosen = try fixture.fixture(explicit, version: "29.0")
    let data = try fixture.fixture(fallback[1])
    let first = try fixture.fixture(fallback[0])
    let before = try fm.subpathsOfDirectory(atPath: shared.path).sorted()
    func discovered(_ roots: [URL], _ locations: [URL]) throws -> [String] {
      try DictionaryDiscovery.scanWithFallback(roots: roots, fallback: locations).releases.map(\.sourceSignature)
    }
    XCTAssertEqual(try discovered([explicit], fallback), [chosen.sourceSignature])
    XCTAssertEqual(try discovered([], fallback), [first.sourceSignature])
    XCTAssertEqual(try discovered([root.appending(path: "missing")], Array(fallback.dropFirst())), [data.sourceSignature])
    XCTAssertFalse(try discovered([], [shared]).isEmpty)
    XCTAssertEqual(try fm.subpathsOfDirectory(atPath: shared.path).sorted(), before)
  }
}
