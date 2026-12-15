// OWNER: lead (contract). App-wide state: the open documents and which one menus act on.
import AppKit
import Observation
import VectaCore

@MainActor
@Observable
public final class AppModel {
    public static let shared = AppModel()

    public private(set) var sessions: [EditorSession] = []
    /// The session of the frontmost document window; menus act on it.
    public var activeSession: EditorSession?

    /// Installed by a live window so models can open and close scenes.
    @ObservationIgnored public var openWindow: ((UUID) -> Void)?
    @ObservationIgnored public var openStartWindow: (() -> Void)?
    @ObservationIgnored public var closeStartWindow: (() -> Void)?

    @ObservationIgnored var openingFiles: [URL: Task<EditorSession?, Never>] = [:]

    public init() {}

    public func session(_ id: UUID) -> EditorSession? { sessions.first { $0.id == id } }

    /// Registers a document and shows its window.
    @discardableResult
    public func open(_ document: Document, name: String = "Untitled", fileURL: URL? = nil) -> EditorSession {
        let session = EditorSession(document: document, name: name, fileURL: fileURL)
        sessions.append(session)
        activeSession = session
        openWindow?(session.id)
        return session
    }

    public func close(_ session: EditorSession) {
        sessions.removeAll { $0 === session }
        if activeSession === session { activeSession = sessions.last }
        if sessions.isEmpty { openStartWindow?() }
    }
}
