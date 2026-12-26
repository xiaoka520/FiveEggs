import Foundation
import Observation

@MainActor
final class CampusWidgetPublisher {
    private var source: CompanionDataSource?
    private var observationID = UUID()

    func setSource(_ source: CompanionDataSource?) {
        self.source = source
        observationID = UUID()
        observe(observationID)
    }

    func republish() {
        CampusWidgetStore.publish(source?.content)
        AppDebug.log("widget.republish")
    }

    private func observe(_ id: UUID) {
        guard id == observationID else { return }
        let content = withObservationTracking {
            source?.content
        } onChange: { [weak self] in
            guard let publisher = self else { return }
            Task { @MainActor in publisher.observe(id) }
        }
        CampusWidgetStore.publish(content)
        AppDebug.log("widget.publish hasContent=\(content != nil)")
    }
}
