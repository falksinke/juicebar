import AppKit

enum FinderActions {
    @MainActor static func handle(_ url: URL) {
        guard let request = URLComponents(url: url, resolvingAgainstBaseURL: false),
              request.scheme == "juicebar", request.host == "clone",
              let path = request.queryItems?.first(where: { $0.name == "path" })?.value else { return }
        let settings = MountSettings.load()
        do {
            _ = try DriveCommand.checkedPath(path, mount: settings.mountPoint)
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
