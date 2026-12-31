// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Blackpaw Studio. Appwright, host/EditRunKit/Sources/EditRunKit/SDK/Index/SDKIndexError.swift
// Lumo adaptation 2026-12-31: AW namespace; local checksum, bundle and CRC adapters. See DeviceBuild/Notices.
import Foundation

public enum AWSDKIndexError: Error, Equatable, Sendable {
    /// The index bytes don't match the sha256 pinned in `AWSDKCatalog`.
    case hashMismatch
    /// A newer index format: the app needs an update.
    case unsupportedFormat(Int)
    case malformed
    case invalidPath(String)
    case duplicatePath(String)
    case symlinkEscapes(String)
    case incompleteEntry(String)
    case chunkNotListed(path: String, chunk: Int)
    case chunksNotContiguous(Int)
}
