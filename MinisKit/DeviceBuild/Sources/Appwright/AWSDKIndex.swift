// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Blackpaw Studio. Appwright, host/EditRunKit/Sources/EditRunKit/SDK/Index/SDKIndex.swift
// Lumo adaptation 2026-12-31: AW namespace; local checksum, bundle and CRC adapters. See DeviceBuild/Notices.
import Foundation

/// Where each file of the iOS SDK slice sits inside one Xcode .xip (format 1).
/// See docs/sdk-index-format.md. Decode with `AWSDKIndex.decode`, which also validates.
public struct AWSDKIndex: Codable, Equatable, Sendable {
    public static let supportedFormat = 1

    public let format: Int
    public let sdkName: String
    public let sdkVersion: String
    public let xcodeBuild: String
    /// In-archive path of the real SDK dir; entry paths are relative to it.
    public let sdkPrefix: String
    public let xip: Xip
    public let totals: Totals
    /// Needed pbzx chunks, sorted by `i`.
    public let chunks: [Chunk]
    public let entries: [Entry]

    public struct Xip: Codable, Equatable, Sendable {
        public let url: URL
        public let size: Int
        public let contentOffset: Int
        public let contentLength: Int
    }

    public struct Totals: Codable, Equatable, Sendable {
        public let downloadBytes: Int
        public let installedBytes: Int
        public let files: Int
    }

    public struct Chunk: Codable, Equatable, Sendable {
        public let i: Int
        /// Absolute offset of the chunk's data in the .xip.
        public let off: Int
        public let clen: Int
        public let ulen: Int
        /// Offset of the chunk's output in the decompressed cpio stream.
        public let uoff: Int
        public let raw: Bool
    }

    public enum Kind: String, Codable, Sendable { case file, dir, symlink }
    public enum Transform: String, Codable, Sendable { case tbdArm64 = "tbd-arm64" }

    public struct Entry: Codable, Equatable, Sendable {
        public let path: String
        public let kind: Kind
        public let mode: Int?
        public let target: String?
        public let chunk: Int?
        /// The odc header's offset in the decompressed stream.
        public let hdr: Int?
        /// The archive entry's data size (before any transform).
        public let size: Int?
        /// Hash of the bytes written, after `transform`.
        public let sha256: String?
        /// Archive name at `hdr` (without "./") when it isn't `sdkPrefix/path`.
        public let src: String?
        public let transform: Transform?

        public init(path: String, kind: Kind, mode: Int? = nil, target: String? = nil, chunk: Int? = nil, hdr: Int? = nil,
                    size: Int? = nil, sha256: String? = nil, src: String? = nil, transform: Transform? = nil) {
            self.path = path; self.kind = kind; self.mode = mode; self.target = target; self.chunk = chunk
            self.hdr = hdr; self.size = size; self.sha256 = sha256; self.src = src; self.transform = transform
        }
    }

    /// Checks `format` before anything else, then decodes and validates.
    public static func decode(_ data: Data) throws -> AWSDKIndex {
        struct Header: Decodable { let format: Int }
        let format: Int
        do { format = try JSONDecoder().decode(Header.self, from: data).format } catch { throw AWSDKIndexError.malformed }
        guard format == supportedFormat else { throw AWSDKIndexError.unsupportedFormat(format) }
        let index: AWSDKIndex
        do { index = try JSONDecoder().decode(AWSDKIndex.self, from: data) } catch { throw AWSDKIndexError.malformed }
        try index.validate()
        return index
    }
}

extension AWSDKIndex {
    /// File entries in `hdr` order.
    public var files: [Entry] { entries.filter { $0.kind == .file } }

    /// The cpio name stored at a file entry's `hdr` (Apple writes "./"-prefixed names).
    public func archiveName(of entry: Entry) -> String { "./" + (entry.src ?? "\(sdkPrefix)/\(entry.path)") }

    /// Offset just past a file entry's data in the decompressed stream.
    public func dataEnd(of entry: Entry) -> Int? {
        guard let hdr = entry.hdr, let size = entry.size else { return nil }
        return hdr + AWODCHeader.length + archiveName(of: entry).utf8.count + 1 + size
    }
}
