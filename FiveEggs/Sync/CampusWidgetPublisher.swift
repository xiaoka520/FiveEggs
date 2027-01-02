import Foundation
import Observation

@MainActor
final class CampusWidgetPublisher {
    private let writes = DispatchQueue(label: "top.listfx.FiveEggs.widget-publish", qos: .utility)
    private let publish: @Sendable (WatchSnapshot.Content?) -> Void
    private var pending: DispatchWorkItem?

    init(publish: @escaping @Sendable (WatchSnapshot.Content?) -> Void = { CampusWidgetStore.publish($0) }) {
        self.publish = publish
    }

    private var source: CompanionDataSource?
    private var observationID = UUID()

    func setSource(_ source: CompanionDataSource?) {
        if self.source != nil, source != nil, self.source !== source { enqueue(nil) }
        self.source = source
        observationID = UUID()
        observe(observationID)
    }

    func republish() {
        enqueue(source?.content)
        AppDebug.log("widget.republish")
    }

    private func enqueue(_ content: WatchSnapshot.Content?) {
        pending?.cancel()
        pending = nil
        guard let content else {
            // Logout must finish clearing after any already executing write.
            writes.sync { publish(nil) }
            return
        }
        let work = DispatchWorkItem { [publish] in publish(content) }
        pending = work
        writes.async(execute: work)
    }

    private func observe(_ id: UUID) {
        guard id == observationID else { return }
        let content = withObservationTracking {
            source?.content
        } onChange: { [weak self] in
            guard let publisher = self else { return }
            Task { @MainActor in publisher.observe(id) }
        }
        enqueue(content)
        AppDebug.log("widget.publish hasContent=\(content != nil)")
    }
}
