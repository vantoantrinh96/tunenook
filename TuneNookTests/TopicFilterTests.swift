import Foundation
import SwiftData
import Testing
@testable import TuneNook

@MainActor
struct TopicFilterTests {
    let container: ModelContainer
    let context: ModelContext
    let work = Topic(name: "Work", createdAt: Date(timeIntervalSince1970: 1))
    let learn = Topic(name: "Learn", createdAt: Date(timeIntervalSince1970: 2))

    init() throws {
        container = try ModelContainer(
            for: Topic.self, TodoTask.self, FocusSession.self,
            configurations: .init(isStoredInMemoryOnly: true))
        context = container.mainContext
        context.insert(work)
        context.insert(learn)
        try context.save()
    }

    private func task(_ title: String, _ topic: Topic?) -> TodoTask {
        let task = TodoTask(title: title, topic: topic)
        context.insert(task)
        return task
    }

    @Test func topicDeletedElsewhereFallsBackToAll() throws {
        let filter = TopicFilter.topic(learn)
        context.delete(learn)
        try context.save()
        let live = try context.fetch(FetchDescriptor<Topic>())
        #expect(filter.keeping(live) == .all)
        #expect(TopicFilter.topic(work).keeping(live) == .topic(work))
        #expect(TopicFilter.all.keeping([]) == .all)
    }

    @Test func groupsFollowTopicOrderAndKeepTaskOrder() {
        let a = task("a", learn), b = task("b", work), c = task("c", learn)
        let groups = TopicTaskGroup.groups([a, b, c], topics: [work, learn], includeEmpty: false)
        #expect(groups.map(\.topic?.name) == ["Work", "Learn"])
        #expect(groups.map { $0.tasks.map(\.title) } == [["b"], ["a", "c"]])
    }

    @Test func emptyTopicsShowOnlyWhenAsked() {
        let a = task("a", learn)
        #expect(TopicTaskGroup.groups([a], topics: [work, learn], includeEmpty: false).map(\.topic?.name) == ["Learn"])
        #expect(TopicTaskGroup.groups([a], topics: [work, learn], includeEmpty: true).map(\.topic?.name) == ["Work", "Learn"])
    }

    @Test func tasksWithoutATopicComeLast() {
        let orphan = task("orphan", nil), a = task("a", work)
        let groups = TopicTaskGroup.groups([orphan, a], topics: [work], includeEmpty: true)
        #expect(groups.map(\.topic?.name) == ["Work", nil])
        #expect(groups.last?.tasks.map(\.title) == ["orphan"])
    }

    @Test func newTaskGoesToTheLastUsedTopic() {
        let topics = [work, learn]
        #expect(NewTaskTopic.pick(from: topics, lastID: learn.syncID.uuidString) == learn)
        #expect(NewTaskTopic.pick(from: topics, lastID: "") == work)
        #expect(NewTaskTopic.pick(from: topics, lastID: UUID().uuidString) == work)
        #expect(NewTaskTopic.pick(from: [], lastID: "") == nil)
    }
}
