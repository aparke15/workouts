import SwiftUI
import WorkoutDomain
import WorkoutStore

/// Present only from the currently visible view, including a program sheet.
struct SaveFailureAlert: ViewModifier {
    @Environment(TrainingModel.self) private var model
    let inEditor: Bool

    func body(content: Content) -> some View {
        let presented = Binding(
            get: { model.showFailure && (model.editor != nil || model.correction != nil || model.historyEditor != nil) == inEditor },
            set: { model.showFailure = $0 }
        )
        content.alert("Couldn’t save", isPresented: presented, presenting: model.retry) { retry in
            Button("Retry") { retry() }
            Button("Cancel", role: .cancel) { model.retry = nil }
        } message: { _ in
            Text("Nothing changed. Check your entries and free space, then try again.")
        }
    }
}
