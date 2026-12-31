// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Blackpaw Studio. Appwright, host/EditRunKit/Sources/EditRunKit/SDK/Index/SDKIndexLoader.swift
// Lumo adaptation 2026-12-31: AW namespace; local checksum, bundle and CRC adapters. See DeviceBuild/Notices.
import CryptoKit
import Foundation

public protocol AWSDKIndexSource: Sendable {
    func bytes() async throws -> Data
}

/// Loads the pinned index: the bundled copy first, then the remote one; the hash is checked
/// before anything is decoded.
public struct AWSDKIndexLoader: Sendable {
    public let bundled: any AWSDKIndexSource
    public let remote: (any AWSDKIndexSource)?
    public let pin: AWSDKCatalog.Pin

    public init(bundled: any AWSDKIndexSource, remote: (any AWSDKIndexSource)?, pin: AWSDKCatalog.Pin) {
        self.bundled = bundled; self.remote = remote; self.pin = pin
    }

    public func load() async throws -> AWSDKIndex {
        do {
            return try await verified(bundled)
        } catch {
            guard let remote else { throw error }
            return try await verified(remote)
        }
    }

    private func verified(_ source: any AWSDKIndexSource) async throws -> AWSDKIndex {
        let data = try await source.bytes()
        guard SHA256.hash(data: data).map({ String(format:"%02x", $0) }).joined() == pin.indexSHA256 else { throw AWSDKIndexError.hashMismatch }
        let index = try AWSDKIndex.decode(data)
        guard index.sdkName == pin.sdkName, index.sdkVersion == pin.sdkVersion else { throw AWSDKIndexError.malformed }
        return index
    }
}

/// An index file on disk, such as the copy bundled with the app.
public struct AWFileIndexSource: AWSDKIndexSource {
    public let url: URL
    public init(url: URL) { self.url = url }
    public func bytes() async throws -> Data { try Data(contentsOf: url) }
}
