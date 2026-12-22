import PerchKit
import SwiftUI

/// A `[[link]]` that could mean more than one note: Perch asks which one, rather than guessing.
struct LinkChoice: Identifiable, Equatable {
    var target: String
    var paths: [String]
    var id: String { target + "\n" + paths.joined(separator: "\n") }
}

/// Asks which note a link means, one button for each, with its folder.
struct LinkChoiceDialog: ViewModifier {
    @Binding var choice: LinkChoice?
    let open: (String) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Which \(choice?.target ?? "note")?",
            isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
            titleVisibility: .visible,
            presenting: choice
        ) { choice in
            ForEach(choice.paths, id: \.self) { path in
                Button(path) { open(path) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text("\(choice.paths.count) notes match this link. Rename one, or link to it by its path.")
        }
    }
}
