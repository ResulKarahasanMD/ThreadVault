import CoreServices
import Foundation

public enum DirectoryMonitorError: Error, Sendable, Equatable {
    case streamCreateFailed
    case alreadyRunning
    case notRunning
}

/// Thin FSEvents wrapper. Delivers batches of changed paths on a private queue.
public final class FSEventDirectoryMonitor: @unchecked Sendable {
    public private(set) var roots: [URL]
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "local.threadvault.fsevents")
    private let onEvents: @Sendable ([URL]) -> Void
    private let latencySeconds: CFTimeInterval

    public init(
        roots: [URL],
        latencySeconds: CFTimeInterval = 0.5,
        onEvents: @escaping @Sendable ([URL]) -> Void
    ) {
        self.roots = roots
        self.latencySeconds = latencySeconds
        self.onEvents = onEvents
    }

    public func start() throws {
        guard stream == nil else { throw DirectoryMonitorError.alreadyRunning }
        let paths = roots.map(\.path)
        guard !paths.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )

        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, numEvents, eventPaths, _, _ in
                guard let info else { return }
                let monitor = Unmanaged<FSEventDirectoryMonitor>.fromOpaque(info).takeUnretainedValue()
                monitor.handleCallback(numEvents: numEvents, eventPaths: eventPaths)
            },
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latencySeconds,
            flags
        ) else {
            throw DirectoryMonitorError.streamCreateFailed
        }

        stream = created
        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    public func updateRoots(_ newRoots: [URL]) throws {
        let wasRunning = stream != nil
        if wasRunning { stop() }
        roots = newRoots
        if wasRunning { try start() }
    }

    deinit {
        stop()
    }

    private func handleCallback(numEvents: Int, eventPaths: UnsafeMutableRawPointer) {
        guard let array = unsafeBitCast(eventPaths, to: NSArray.self) as? [Any] else { return }
        var urls: [URL] = []
        urls.reserveCapacity(numEvents)
        for index in 0..<min(numEvents, array.count) {
            if let string = array[index] as? String {
                urls.append(URL(fileURLWithPath: string))
            } else if let nsString = array[index] as? NSString {
                urls.append(URL(fileURLWithPath: nsString as String))
            }
        }
        guard !urls.isEmpty else { return }
        onEvents(urls)
    }
}
