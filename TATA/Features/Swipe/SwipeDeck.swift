// Keep the current item at the end of a stack so advancing, deleting and
// undoing do not shift every remaining item in the library.
nonisolated struct SwipeDeck<Element>: RandomAccessCollection {
    private var visited: [Element] = []
    private var upcoming: [Element] = []

    var startIndex: Int { 0 }
    var endIndex: Int { visited.count + upcoming.count }
    var position: Int { visited.count }

    subscript(index: Int) -> Element {
        index < position ? visited[index] : upcoming[endIndex - index - 1]
    }

    mutating func reset(_ items: [Element]) {
        visited = []
        upcoming = items.reversed()
    }

    mutating func move(to index: Int) {
        precondition((0...endIndex).contains(index))
        while position < index { visited.append(upcoming.removeLast()) }
        while position > index { upcoming.append(visited.removeLast()) }
    }

    mutating func removeCurrent() {
        upcoming.removeLast()
    }

    mutating func restoreCurrent(_ item: Element) {
        upcoming.append(item)
    }

    mutating func removeAll(where matches: (Element) -> Bool) {
        visited.removeAll(where: matches)
        upcoming.removeAll(where: matches)
    }
}
