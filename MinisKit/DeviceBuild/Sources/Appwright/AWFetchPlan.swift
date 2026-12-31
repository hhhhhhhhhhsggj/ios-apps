// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Blackpaw Studio. Appwright, host/EditRunKit/Sources/EditRunKit/SDK/Install/FetchPlan.swift
// Lumo adaptation 2026-12-31: AW namespace; local checksum, bundle and CRC adapters. See DeviceBuild/Notices.
import Foundation

/// The files already written and verified; persisted so a restart skips them.
struct AWInstallJournal: Codable, Equatable, Sendable {
    let completed: Set<String>
    init(completed: Set<String> = []) { self.completed = completed }
    func adding(_ path: String) -> AWInstallJournal { AWInstallJournal(completed: completed.union([path])) }
}

/// One HTTP Range request: consecutive chunks (and the pbzx headers between them) plus the
/// files to extract from them.
struct AWRangeRequest: Equatable, Sendable {
    let chunks: [AWSDKIndex.Chunk]
    /// Files whose header sits in these chunks, in `hdr` order.
    let files: [AWSDKIndex.Entry]

    var byteRange: Range<Int> { chunks.first!.off..<(chunks.last!.off + chunks.last!.clen) }
    var byteCount: Int { byteRange.count }
}

/// Turns the index and the journal into Range requests: one per run of consecutive needed
/// chunks, skipping runs whose files are all done. A partly done run restarts at the chunk
/// holding the header of its first unfinished file and stops at the last chunk an unfinished
/// file needs, so resume works at chunk granularity.
enum AWFetchPlan {
    static func make(index: AWSDKIndex, journal: AWInstallJournal) -> [AWRangeRequest] {
        index.runs.compactMap { pending(chunks: $0.chunks, files: $0.files, index: index, journal: journal) }
    }

    /// What's left of one request after a failure: nil when the journal has all its files.
    static func resume(_ request: AWRangeRequest, index: AWSDKIndex, journal: AWInstallJournal) -> AWRangeRequest? {
        pending(chunks: request.chunks, files: request.files, index: index, journal: journal)
    }

    private static func pending(chunks: [AWSDKIndex.Chunk], files: [AWSDKIndex.Entry], index: AWSDKIndex,
                                journal: AWInstallJournal) -> AWRangeRequest? {
        let pending = files.filter { !journal.completed.contains($0.path) }
        guard let firstChunk = pending.compactMap(\.chunk).min(),
              let end = pending.compactMap({ index.dataEnd(of: $0) }).max() else { return nil }
        return AWRangeRequest(chunks: chunks.filter { $0.i >= firstChunk && $0.uoff < end }, files: pending)
    }
}
