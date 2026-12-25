import Foundation

public actor MedDRALibrary {
    public let cacheDirectory: URL
    private var cached=[String:Mdx2Reader](), order=[String]()
    public init(cacheDirectory:URL) { self.cacheDirectory=cacheDirectory }
    public func release(_ release:MedDRARelease,progress:@escaping @Sendable (BuildProgress)->Void={_ in}) async throws -> Mdx2Reader {
        guard try DictionaryDiscovery.signature(directories: release.directories, synonyms: release.synonymFiles)==release.sourceSignature else { throw MedDRAError.sourceChanged }
        let key="v\(Mdx2Format.version)-"+release.version+"-"+release.sourceSignature
        if let reader=cached[key] { order.removeAll{$0==key};order.append(key);return reader }
        try Mdx2Builder.validateDestination(release: release, destination: cacheDirectory.appendingPathComponent("cache.mdx2"))
        try FileManager.default.createDirectory(at:cacheDirectory,withIntermediateDirectories:true)
        let destination=cacheDirectory.appendingPathComponent(key+".mdx2")
        let task=Task.detached(priority:.userInitiated) {
            try Task.checkCancellation()
            if let reader=try? Mdx2Reader(url:destination,expectedSignature:release.sourceSignature) { return reader }
            try Mdx2Builder.build(release:release,destination:destination,progress:progress)
            try Task.checkCancellation()
            return try Mdx2Reader(url:destination,expectedSignature:release.sourceSignature)
        }
        let reader=try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
        for old in order where cached[old]?.dictionaryVersion==release.version { cached.removeValue(forKey:old) }
        order.removeAll{cached[$0]==nil}
        cached[key]=reader;order.removeAll{$0==key};order.append(key)
        while order.count>2 { cached.removeValue(forKey:order.removeFirst()) }
        return reader
    }
    public func clearMemoryCache() { cached.removeAll();order.removeAll() }
    public var cachedVersions: [String] { order.compactMap{cached[$0]?.dictionaryVersion} }
}
