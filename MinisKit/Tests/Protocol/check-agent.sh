#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
D=$(mktemp -d)
trap 'rm -f "$D/agent" "$D/guest"; rmdir "$D"' EXIT
xcrun --sdk macosx swiftc -parse-as-library \
  MinisKit/Core/Models.swift MinisKit/Core/RunCheckpoint.swift MinisKit/Core/LLM.swift \
  MinisKit/Core/ReasoningEffort.swift MinisKit/Core/EffortProbe.swift \
  MinisKit/Core/DevHTTPServer.swift MinisKit/Core/MCPWire.swift Tests/Protocol/AgentCheck.swift \
  -o "$D/agent"
"$D/agent"
xcrun --sdk macosx swiftc -O -parse-as-library MinisKit/Core/GuestKitSession.swift \
  Tests/GuestKit/CommandCheck.swift -o "$D/guest"
"$D/guest" --bench
