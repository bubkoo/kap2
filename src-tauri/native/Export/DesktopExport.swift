import AppKit
import AVFoundation

@MainActor
struct DesktopExport {
    enum Destination: Equatable {
        case disk, clipboard, application, plugin(String)

        var key: String {
            switch self {
            case .disk: "disk"
            case .clipboard: "clipboard"
            case .application: "application"
            case .plugin(let id): id
            }
        }
    }

    let source: URL
    let format: VideoExport
    let range: CMTimeRange
    let size: ExportSize
    let fps: Int
    let loops: Bool
    let lossyGIF: Bool
    let muteAudio: Bool
    let destination: Destination
    let editPlugin: String?

    var gifTrialInput: VideoExport.GIFInput? {
        guard format == .gif, editPlugin == nil else { return nil }
        let settings = GIFSettings(fps: fps, outputSize: size, loops: loops, lossy: lossyGIF)
        return VideoExport.GIFInput(source: source, range: range, settings: settings)
    }

    func job(id: UUID, to file: URL, collisions: VideoExport.CollisionPolicy) -> ExportService.Job {
        ExportService.Job(id: id, source: source, destination: file, format: format, collisions: collisions,
            settings: .init(gifSettings: GIFSettings(lossy: lossyGIF), muteAudio: muteAudio,
                            size: size, fps: fps, loops: loops))
    }

    func run(_ job: ExportService.Job, application: URL?, preparedGIF: VideoExport.PreparedGIF? = nil,
             progress: @escaping ExportService.Progress) async throws
        -> ExportService.Output {
        let file = job.destination
        let folder = file.deletingLastPathComponent()
        let workspace = folder.appending(path: ".Kap2-edit-\(UUID().uuidString)", directoryHint: .isDirectory)
        var completed = false
        defer {
            try? FileManager.default.removeItem(at: workspace)
            if !completed, destination != .disk { try? FileManager.default.removeItem(at: folder) }
        }
        if job.collisions != .number { try VideoExport.validateDestination(file, for: source) }
        if destination != .disk {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var inputSource = source
        var exportRange = range
        if let service = KapPlugins.shared.service(editPlugin, kind: .edit) {
            progress(L10n.text("export.result.preparing"), nil)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let input = workspace.appending(path: "input.mp4")
            let edited = workspace.appending(path: "edited.mp4")
            try await VideoExport.mp4.write(source: inputSource, destination: input, range: exportRange,
                                              muteAudio: muteAudio, size: size, fps: fps)
            progress(service.title, nil)
            try await KapPlugins.shared.edit(service, input: input, output: edited, format: format,
                size: size, fps: fps, duration: exportRange.duration.seconds,
                muteAudio: muteAudio, loops: loops, progress: progress)
            inputSource = edited
            let asset = AVURLAsset(url: edited)
            let length = try await asset.load(.duration)
            guard length.seconds.isFinite, length.seconds > 0 else {
                throw KapPluginError(L10n.text("plugins.edit.invalidOutput", ["name": service.title]))
            }
            exportRange = CMTimeRange(start: .zero, duration: length)
        } else if editPlugin != nil {
            throw KapPluginError(L10n.text("plugins.edit.unavailable"))
        }
        let deliver = { (file: URL) async throws -> L10n.Message? in
            progress(L10n.text("export.result.delivering"), nil)
            switch destination {
            case .disk: return nil
            case .clipboard:
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                guard pasteboard.writeObjects([file as NSURL]) else {
                    throw KapPluginError(L10n.text("export.copyFailed"))
                }
                return .init("export.copiedToClipboard")
            case .application:
                guard let application else { return nil }
                let configuration = NSWorkspace.OpenConfiguration()
                _ = try await NSWorkspace.shared.open([file], withApplicationAt: application,
                                                       configuration: configuration)
                return .init("export.openedIn", ["name": application.deletingPathExtension().lastPathComponent])
            case .plugin(let id):
                guard let service = KapPlugins.shared.service(id, kind: .share) else {
                    throw KapPluginError(L10n.text("plugins.share.unavailable"))
                }
                let exportSource = inputSource
                let trimmedRange = exportRange
                var alternatives: [VideoExport: Task<URL, Error>] = [:]
                defer { alternatives.values.forEach { $0.cancel() } }
                try await KapPlugins.shared.share(service, file: file, format: format,
                    progress: progress) { alternate in
                    if alternate == format { return file }
                    if let converted = alternatives[alternate] { return try await converted.value }
                    let target = folder.appending(path: alternate.rawValue, directoryHint: .isDirectory)
                    let converted = Task {
                        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                        let alternateFile = target.appending(path: file.deletingPathExtension().lastPathComponent)
                            .appendingPathExtension(alternate.fileExtension)
                        try await alternate.write(source: exportSource, destination: alternateFile, range: trimmedRange,
                            gifSettings: GIFSettings(lossy: lossyGIF),
                            muteAudio: muteAudio, size: size, fps: fps, loops: loops)
                        return alternateFile
                    }
                    alternatives[alternate] = converted
                    return try await converted.value
                }
                return .init("export.pluginCompleted", ["name": service.title])
            }
        }
        let output = try await ExportService.complete(writing: {
            try await job.write(source: inputSource, range: exportRange, preparedGIF: preparedGIF, reporting: progress)
        }, delivering: destination == .disk ? nil : deliver)
        completed = true
        return output
    }
}
