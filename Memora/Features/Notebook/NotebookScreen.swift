//
//  NotebookScreen.swift
//  Memora
//
//  Wraps the notebook and resolves navigation intents into real notebook
//  positions.
//
//  This is where "Go to this note" and "Continue writing" actually land.
//  Neither of them opens the notebook at the top: both resolve a stable
//  `NotebookLocation` and scroll to it, growing the notebook first if the
//  destination is beyond the current end.
//

import SwiftUI
import SwiftData

struct NotebookScreen: View {

    @Environment(\.navigator) private var navigator
    @Environment(\.notebookEngine) private var engine
    @Environment(\.notebookStore) private var store
    @Environment(\.toastCenter) private var toast

    var body: some View {
        NotebookView()
            .task(id: navigator.notebookIntent) {
                await resolveIntent()
            }
    }

    private func resolveIntent() async {
        guard let intent = navigator.consumeNotebookIntent() else { return }

        switch intent {
        case .resume:
            await engine.requestRestoreLastViewed()

        case .continueWriting:
            let restored = await engine.requestContinueWriting()
            if !restored {
                // Nothing written yet — say so rather than pretending.
                toast.show("This is the first page. Start writing.")
            }

        case .goToNote(let id):
            await goToNote(id)
        }
    }

    /// The exact behaviour required of "Go to this note":
    ///   identify the note → identify its notebook document → identify its
    ///   persistent location → open the notebook → scroll to that location →
    ///   frame it → highlight it briefly → leave everything else alone.
    private func goToNote(_ id: UUID) async {
        guard let snapshot = await store.noteDescriptor(id: id) else {
            toast.show("That note couldn't be found.")
            return
        }
        guard let location = snapshot.location else {
            // A note with no anchor is a bug we can survive: tell the truth
            // instead of scrolling somewhere arbitrary.
            toast.show("That note doesn't have a position on the page yet.")
            return
        }
        let moved = engine.requestJump(to: location, focus: true, animated: true)
        if !moved {
            toast.show("That part of the notebook couldn't be opened.")
        }
    }
}
