// WindowRecorder — records one window with ScreenCaptureKit and throws the frames
// away. It exists so the demo can trigger AppKit's recording button: while a window
// is captured this way, AppKit treats it as shared and shows the purple pill in place
// of the traffic lights. (Recording a window with the system's screenshot tool,
// ⌘⇧5, doesn't.)
//
// Needs Screen Recording permission for the app that launched the demo (e.g. the
// terminal running `swift run`); macOS asks the first time.

import AppKit
import ScreenCaptureKit

@available(macOS 12.3, *)
@MainActor
final class WindowRecorder {
    enum State: Equatable {
        case off, starting, recording
        case failed(String)
    }

    private(set) var state = State.off { didSet { onChange?(state) } }
    var onChange: ((State) -> Void)?
    private var stream: SCStream?
    private let sink = FrameSink()

    /// Starts recording `window`. Errors (no permission, window not found) end in `.failed`.
    func start(_ window: NSWindow) {
        guard state != .starting, state != .recording else { return }
        state = .starting
        let windowID = CGWindowID(window.windowNumber)
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
            // SCWindow isn't Sendable; it is only handed over to the main queue here.
            let target = Unchecked(content?.windows.first { $0.windowID == windowID })
            let message = error?.localizedDescription ?? "window \(windowID) not found"
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.state == .starting else { return } // stopped meanwhile
                    guard let target = target.value else { self.state = .failed(message); return }
                    self.begin(capturing: target)
                }
            }
        }
    }

    private func begin(capturing target: SCWindow) {
        let config = SCStreamConfiguration()
        config.width = 2 // only the capture matters, not the frames
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target),
                              configuration: config, delegate: nil)
        do {
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        self.stream = stream
        let started = ObjectIdentifier(stream)
        stream.startCapture { error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.stream.map(ObjectIdentifier.init) == started else { return } // stopped meanwhile
                    if let error {
                        self.stream = nil
                        self.state = .failed(error.localizedDescription)
                    } else {
                        self.state = .recording
                    }
                }
            }
        }
    }

    func stop() {
        stream?.stopCapture { _ in }
        stream = nil
        state = .off
    }
}

private struct Unchecked<T>: @unchecked Sendable { let value: T; init(_ value: T) { self.value = value } }

/// Receives the frames and drops them.
@available(macOS 12.3, *)
private final class FrameSink: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "TrafficJamDemo.frames")
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {}
}
