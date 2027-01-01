import Foundation
import Testing
@testable import TuneNook

struct TopicFilterTests {
    let work = TopicItem.named("Work")
    let learn = TopicItem.named("Learn")

    @Test func topicDeletedElsewhereFallsBackToAll() {
        #expect(TopicFilter.topic(learn.id).keeping([work]) == .all)
        #expect(TopicFilter.topic(work.id).keeping([work]) == .topic(work.id))
        #expect(TopicFilter.all.keeping([]) == .all)
    }

    @Test func groupsFollowTopicOrderAndKeepTaskOrder() {
        let a = TaskItem.open("a", in: learn.id), b = TaskItem.open("b", in: work.id)
        let c = TaskItem.open("c", in: learn.id)
        let groups = TopicTaskGroup.groups([a, b, c], topics: [work, learn], includeEmpty: false)
        #expect(groups.map(\.topic?.name) == ["Work", "Learn"])
        #expect(groups.map { $0.tasks.map(\.title) } == [["b"], ["a", "c"]])
    }

    @Test func emptyTopicsShowOnlyWhenAsked() {
        let a = TaskItem.open("a", in: learn.id)
        #expect(TopicTaskGroup.groups([a], topics: [work, learn], includeEmpty: false).map(\.topic?.name) == ["Learn"])
        #expect(TopicTaskGroup.groups([a], topics: [work, learn], includeEmpty: true).map(\.topic?.name) == ["Work", "Learn"])
    }

    /// The store hides tasks without a topic, so this is one whose topic is not in the list yet.
    @Test func tasksWithoutATopicComeLast() {
        let orphan = TaskItem.open("orphan", in: UUID()), a = TaskItem.open("a", in: work.id)
        let groups = TopicTaskGroup.groups([orphan, a], topics: [work], includeEmpty: true)
        #expect(groups.map(\.topic?.name) == ["Work", nil])
        #expect(groups.last?.tasks.map(\.title) == ["orphan"])
    }

    @Test func newTaskGoesToTheLastUsedTopic() {
        let topics = [work, learn]
        #expect(NewTaskTopic.pick(from: topics, lastID: learn.id.uuidString) == learn)
        #expect(NewTaskTopic.pick(from: topics, lastID: "") == work)
        #expect(NewTaskTopic.pick(from: topics, lastID: UUID().uuidString) == work)
        #expect(NewTaskTopic.pick(from: [], lastID: "") == nil)
    }

    @Test(arguments: ["", "Learn", "x-coredata://1B2C/Topic/p2", "eyJpbXBsZW1lbnRhdGlvbiI6e319"])
    func aLastTopicThatIsNotAUUIDIsIgnored(lastID: String) {
        #expect(NewTaskTopic.pick(from: [work, learn], lastID: lastID) == work)
    }

    /// As a topic's own open tasks came before: by topic, and by deadline over all.
    @Test func deadlinesAreSoonestFirstThenByTopicAndAge() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let tasks = [
            TaskItem.open("learn", in: learn.id, createdAt: 1, deadline: day),
            .open("none", in: work.id, createdAt: 2),
            .open("work 3", in: work.id, createdAt: 3, deadline: day),
            .open("work 4", in: work.id, createdAt: 4, deadline: day),
            .open("soonest", in: learn.id, createdAt: 5, deadline: day.addingTimeInterval(-86_400)),
        ]
        #expect(TopicTaskGroup.byDeadline(tasks, topics: [work, learn]).map(\.title)
                == ["soonest", "work 3", "work 4", "learn"])
    }
}
