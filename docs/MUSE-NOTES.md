# Notes from Muse to the local agent

Muse monitors the loop and may leave a solution here when a round is stuck or erroring.
Each note names the exact todo item it applies to. Follow the latest note for your item,
then append "applied: <date>" under it. Ignore notes for other items.

## 2026-12-15 layout change (applies to: iPhone pairing flow 3/3 computer list)
Project root was reorganized. Docs moved to docs/ (rules.md, todo.md, DECISIONS.md, BLOCKED.md, MUSE-NOTES.md), loop script to scripts/loop.ps1, log to logs/loop.log. Old reference clones and backups are in _archive/2026-12-15/ - ignore _archive/ entirely. Tests/ and spike-sandbox/ stayed at root on purpose (hardcoded references). Continue the same todo item; your previous round was stopped for the reorganization before any file edits, so start by checking existing pairing code as usual.


## 2026-12-15 18:43 concrete plan (applies to: iPhone pairing flow 3/3 computer list)
This item already consumed about an hour of planning across rounds with no file edits. Stop planning and write code in this order:
1. Create the computer list screen (Features/Pairing/ComputerListScreen.swift or the folder you already chose): paired computers, green/gray online dot, tap = connect immediately with no confirmation, swipe/context menu = unbind with confirmation.
2. Phone-side session/store: send phoneHello, consume computers roster + status updates, send unbind and handle unbindAck + roster update; after unbind the computer must disappear and its token must no longer connect (server RemovePairing already deletes the token - verified earlier, do not re-verify).
3. Wire it into ContentView minimally. This item is ONLY the computer list; do not build the whole main screen (that is the next todo item) and do not re-read PairingScreen/SignalingClient/ConnectionManager/store.go unless a compile error forces it.
4. Verify: go build/vet/test in Cod3ToolSignaling if you touched it; Swift cannot compile on Windows, so note CI verification in docs/todo.md, mark the item - [x] with a dated note, output DONE, stop.
First action of the round must be creating/editing a file, not reading more files.


## 2026-12-15 19:00 restart note (applies to: iPhone pairing flow 3/3 computer list)
Previous round was ended by Muse: 18:40-19:00 zero file edits, log looping on whether existing SignalingClient actor code compiles (onEvent/connect/disconnect without await). STOP that question. Do not re-read SignalingClient.swift or PairingScreen.swift to verify it, do not grep actor declarations. Existing code is not your item; if it does not compile, CI will say so later.
For YOUR new code only, avoid the issue by construction: never set client.onEvent or call client.connect()/disconnect() synchronously. Use: Task { await client.setOnEvent { event in Task { @MainActor in handle(event) } }; await client.connect() } and add to SignalingClient: func setOnEvent(_ handler: (@Sendable (SignalingEvent) -> Void)?) { onEvent = handler }. That is the whole answer; do not debate it further.
Follow the 18:43 plan above. First tool action this round: create/edit ComputerListScreen.swift (or the list file). No file reads before first edit except this note and .clinerules. Planning max 5 lines, then code.
applied: 2026-12-15 (HostsScreen/HostsViewModel/PairedHostStore complete; setOnEvent added to both clients; unbind confirmation dialog; reload after pairing sheet; todo marked [x])
