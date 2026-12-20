import Foundation

enum Visited {
    private static let key = "visited", limit = 5000
    private static var order = UserDefaults.standard.array(forKey: key) as? [Int] ?? []
    private static var ids = Set(order)

    static func contains(_ id: Int) -> Bool { ids.contains(id) }

    static func insert(_ id: Int) {
        guard ids.insert(id).inserted else { return }
        order.append(id)
        if order.count > limit { ids.remove(order.removeFirst()) }
        UserDefaults.standard.set(order, forKey: key)
    }
}
