import Foundation
@testable import ObserverCore

let testSession = UUID()

func stamp(_ relativeMs: Int64) -> EventStamp {
    EventStamp(
        timestamp: Date(timeIntervalSince1970: 1_800_000_000 + Double(relativeMs) / 1000),
        sessionID: testSession,
        relativeMs: relativeMs
    )
}

func context(_ app: String = "Notes", window: String? = "Doc") -> EventContext {
    EventContext(appName: app, windowTitle: window)
}
