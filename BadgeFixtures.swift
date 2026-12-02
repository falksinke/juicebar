import SwiftUI
import AppKit

/// Deterministic preview inputs; never reads the live mount or publishes Finder status.
@MainActor
enum BadgeFixtures {
    static func render(prefix: String) {
        let now = Date()
        let mount = "/JuiceBar-fixture"
        let file = FileEntry(id: mount + "/large.pdf", name: "large.pdf",
                             modified: now.addingTimeInterval(-3600), size: 128_000_000)
        var activity = BadgeActivity()
        activity.update(["large.pdf": ["block-a", "block-b"]], staged: ["block-a", "block-b"], now: now)
        var evidence = FileBadgeEvidence(mount: mount, sampledAt: now, complete: true,
                                         states: activity.states(now: now, mountActivity: true))
        let queued = evidence.state(for: file, now: now)
        precondition(queued == "Queued", "Old files must stay queued while their blocks remain")
        activity.active = true
        activity.update(["large.pdf": ["block-b"]], staged: ["block-b"], now: now)
        evidence.states = activity.states(now: now, mountActivity: true)
        let uploading = evidence.state(for: file, now: now)
        precondition(uploading == "Uploading")
        activity.update([:], staged: [], now: now)
        evidence.states = activity.states(now: now, mountActivity: true)
        let synced = evidence.state(for: file, now: now)
        precondition(synced == "Synced")
        evidence.complete = false
        precondition(evidence.state(for: file, now: now) == "Checking")
        evidence.complete = true
        precondition(evidence.state(for: file, now: now.addingTimeInterval(16)) == "Checking")
        let rewritten = FileEntry(id: file.id, name: file.name, modified: now.addingTimeInterval(1), size: file.size)
        precondition(evidence.state(for: rewritten, now: now.addingTimeInterval(1)) == "Queued",
                     "A file written after the last sample is waiting to upload")
        precondition(file.id == rewritten.id, "A state or write update must keep the row's identity")
        print("Badge fixtures: old staged file Queued → Uploading → Synced; incomplete/stale Checking; post-write Queued; stable row identity PASS")
        let rows = VStack(spacing: 12) {
            FileRow(name: file.name, state: queued)
            FileRow(name: file.name, state: uploading)
            FileRow(name: file.name, state: synced)
            FileRow(name: file.name, state: "Checking")
        }.padding(14)
        Preview.write(rows, to: prefix + "-file-evidence.png", width: 300, dark: false)
        renderReveal(prefix: prefix, file: file)
    }

    private static func renderReveal(prefix: String, file: FileEntry) {
        var selected: URL?
        let existing = RecentFileReveal(exists: { $0 == "/JuiceBar-fixture/large.pdf" }, select: { selected = $0 })
        existing.reveal(file)
        waitForReveal(existing)
        precondition(selected?.path == file.id, "Reveal must select the exact recent file")
        let missing = RecentFileReveal(exists: { _ in false }, select: { _ in
            preconditionFailure("A missing path must never open Finder")
        })
        missing.reveal(file)
        waitForReveal(missing)
        precondition(missing.feedback == "large.pdf moved or was removed.")
        Preview.write(Text(missing.feedback ?? "").font(.system(size: 11)).padding(14),
                      to: prefix + "-recent-missing.png", width: 300, dark: false)
        print("Recent reveal fixtures: selected exact file URL; missing path shows feedback without Finder PASS")
    }

    private static func waitForReveal(_ model: RecentFileReveal) {
        let deadline = Date().addingTimeInterval(2)
        while model.checking && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(!model.checking, "Reveal fixture timed out")
    }
}
