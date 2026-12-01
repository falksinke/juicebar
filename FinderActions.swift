import AppKit

enum FinderActions {
    @MainActor static func handle(_ url: URL) {
        guard let request = URLComponents(url: url, resolvingAgainstBaseURL: false),
              request.scheme == "juicebar", ["clone", "offline"].contains(request.host),
              let path = request.queryItems?.first(where: { $0.name == "path" })?.value else { return }
        let settings = MountSettings.load()
        do {
            _ = try DriveCommand.checkedPath(path, mount: settings.mountPoint)
            if request.host == "offline" {
                let alert = NSAlert()
                alert.messageText = "Make available offline?"
                alert.informativeText = "Add \(path) to your offline projects and download its blocks to this Mac."
                alert.addButton(withTitle: "Add Project")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn { OfflinePins.shared.pin(path: path) }
                return
            }
            let confirm = NSAlert()
            confirm.messageText = "Clone instantly?"
            confirm.informativeText = "Create a numbered sibling of \(path)? Any symlinks in the copy will still point to their original targets."
            confirm.addButton(withTitle: "Clone")
            confirm.addButton(withTitle: "Cancel")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
            guard let script = Bundle.main.path(forResource: "juicebar-clone", ofType: nil) else {
                throw DriveError("The bundled clone helper is missing.")
            }
            Task {
                do {
                    let output = try await Task.detached {
                        _ = try DriveCommand.checkedPath(path, mount: settings.mountPoint)
                        return try DriveCommand.run(script, [path], environment: [
                            "JUICEFS_BINARY": settings.binary, "JUICEBAR_MOUNT": settings.mountPoint])
                    }.value
                    guard let result = output.split(separator: "\n").last, result.hasPrefix(path + " clone ") else {
                        throw DriveError("JuiceFS finished. Check the source folder for the cloned item.")
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: String(result))])
                } catch { NSAlert(error: error).runModal() }
            }
        } catch { NSAlert(error: error).runModal() }
    }
}
