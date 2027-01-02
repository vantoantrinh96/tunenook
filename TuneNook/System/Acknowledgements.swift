import AppKit

/// The licenses of the software in the core, as `scripts/make-acknowledgements.py` wrote them.
@MainActor
enum Acknowledgements {
    static let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt")

    static func open() {
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }
}
