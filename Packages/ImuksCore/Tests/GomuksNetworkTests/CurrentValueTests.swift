import Testing

@testable import GomuksNetwork

struct CurrentValueTests {
    /// Cancelling a follower while the value changes must not lock up: signing out does both at once.
    @Test func followersCanBeCancelledWhileItChanges() async {
        for _ in 0..<3000 {
            let current = CurrentValue(0)
            let following = Task { for await _ in current.values() {} }
            await Task.yield()
            async let changes: Void = { for value in 1...5 { current.set(value) } }()
            following.cancel()
            await changes
            await following.value
            #expect(!current.isFollowed)
        }
    }

    @Test func followersEndUpWithTheLatestValue() async {
        let current = CurrentValue(0)
        let following = Task {
            var last = -1
            for await value in current.values() {
                #expect(value >= last)
                last = value
                if value == 1000 { return true }
            }
            return false
        }
        for value in 1...1000 { current.set(value) }
        #expect(await following.value)
    }
}
