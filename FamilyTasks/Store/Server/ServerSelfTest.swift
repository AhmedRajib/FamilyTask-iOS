#if DEBUG
import Foundation

/// Debug check against the local Famtas server: `simctl launch … -selfTest` makes the same
/// changes the buttons make (new task, checklist, comment, done with a repeat, a place), so
/// the result can be checked on the server from another "phone".
enum ServerSelfTest {
    static func runIfAsked(_ store: FamilyStore) {
        guard ProcessInfo.processInfo.arguments.contains("-selfTest"), !store.isDemo else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let me = store.currentMemberID
            let tomorrow9 = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0,
                                                  of: Date().addingTimeInterval(86_400))!
            var task = FamilyTask(title: "Self-test from iPhone", creatorID: me, assigneeIDs: [me])
            task.dueDate = tomorrow9
            task.repeatRule = .daily
            task.checklist = [ChecklistItem(title: "Step one")]
            store.add(task)
            store.toggleChecklistItem(task: task.id, item: task.checklist[0].id)
            store.addComment(to: task.id, text: "Hello from the iPhone")
            if let comment = store.task(task.id)?.allComments.last { store.react("👍", to: comment.id, in: task.id) }
            store.toggleDone(task.id)
            store.savePlace(Place(name: "Self-test gym", emoji: "🏋️", address: "", latitude: 23.78, longitude: 90.41, radius: 150))
            print("FAMTAS SELFTEST queued", task.id)
        }
    }
}
#endif
