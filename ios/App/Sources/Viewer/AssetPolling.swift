import LightwellCore

extension ImmichClient {
    /// The server finishes edits and new dates in background jobs, after it has answered.
    /// Nil when nothing changed within `limit`.
    nonisolated func asset(
        _ id: String,
        changedWithin limit: Duration,
        where isChanged: @escaping @Sendable (Asset) -> Bool
    ) async -> Asset? {
        await withTaskGroup(of: Asset?.self) { group in
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(700))
                    if let asset = try? await self.fetchAsset(id: id), isChanged(asset) { return asset }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first: Asset? = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
