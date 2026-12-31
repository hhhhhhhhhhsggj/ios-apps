import Foundation

// Standalone macOS tests for the ported production code. No user files or Apple SDK needed.
@main struct StudioChecks {
    static func main() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:tmp) }
        let loader = AWSDKIndexLoader(bundled:AWFileIndexSource(url:URL(fileURLWithPath:CommandLine.arguments[1])),remote:nil,pin:StudioSDK.pin)
        let index = try await loader.load()
        precondition(index.files.count == 6614 && index.xcodeBuild == "27B52")
        precondition(index.runs.reduce(0) { $0 + $1.files.count } == 6614)
        let runs = index.runs
        precondition(index.chunks.reduce(0) { $0 + $1.clen } == index.totals.downloadBytes)
        let headers = (index.chunks.count - runs.count) * AWSDKIndex.pbzxChunkHeaderLength
        precondition(runs.reduce(0) { $0 + $1.byteRange.count } == index.totals.downloadBytes + headers)
        let test = Data("123456789".utf8)
        precondition(AWCRC32.checksum(test) == 0xcbf43926)
        let zip = tmp.appendingPathComponent("Source.zip")
        let code = Data(StudioProject.demo.utf8)
        try AWZipWriter.write([.file("demo/App.swift",data:code,executable:false),.file("demo/Resources/hello.txt",data:test,executable:false)],to:zip)
        let project = try StudioProject.scan(zip)
        precondition(project.sources.count == 1 && project.assets.count == 1 && project.assets[0].relative == "hello.txt")
        precondition(project.sources[0].bytes == code)
        try StudioProject.checkIdentifier("org.example.test",name:"Demo")
        for bad in ["../x.swift","/x.swift",".hidden", "Foo.xcframework/x.swift", "Demo.xcodeproj", "project-guest.yml", "Folder/build.sh", "Package.swift", "a//b.swift"] {
            do { try StudioProject.checkPath(bad); fatalError("unexpected import: \(bad)") } catch is StudioFailure {}
        }
        for bad in ["com.apple.test", "foo..bar", "../a","com.sample x", "no-dot"] {
            do { try StudioProject.checkIdentifier(bad,name:"Example"); fatalError("unexpected id") } catch is StudioFailure {}
        }
        let malicious = tmp.appendingPathComponent("Bad.zip")
        do { try AWZipWriter.write([.file("../outside",data:test,executable:false)],to:malicious); fatalError("archive traversal") } catch is AWZipWriter.ZipError {}
        let binary = tmp.appendingPathComponent("run")
        try test.write(to:binary)
        let archive = tmp.appendingPathComponent("flags.zip")
        try AWZipWriter.write([.directory("Payload"),.file("Payload/Test.app/X",url:binary,executable:true)],to:archive)
        let reader = try AWZipReader(url:archive)
        precondition(reader.entries[1].mode & 0o111 == 0o111)
        let roundTrip = try reader.data(of:reader.entries[1]); precondition(roundTrip == test)
        try fm.createSymbolicLink(at:tmp.appendingPathComponent("link.swift"),withDestinationURL:binary)
        do { _ = try StudioProject.scan(tmp.appendingPathComponent("link.swift")); fatalError("link followed") } catch is StudioFailure {}
        print("SDK index, CRC, project snapshot, scope, symlink and ZIP mode checks passed")
    }
}
