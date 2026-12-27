import LightwellCore

/// The timeline shows only a stack's cover. When that one is trashed, archived or locked alone, the rest would
/// vanish with it, so another photo has to become the cover first.
enum StackActions {
    /// Without archived members: the timeline does not show those anyway.
    static func memberIDs(of stackID: String, client: ImmichClient) async throws -> [String] {
        visibleIDs(try await client.fetchStack(id: stackID))
    }

    /// Returns the new cover, or nil when none was needed or possible.
    @discardableResult
    static func handOverCover(of stackID: String, from assetID: String, client: ImmichClient) async throws -> String? {
        let stack = try await client.fetchStack(id: stackID)
        guard stack.primaryAssetId == assetID, let next = visibleIDs(stack).first(where: { $0 != assetID })
        else { return nil }
        _ = try await client.updateStack(id: stackID, primaryAssetID: next)
        return next
    }

    /// Only the main timeline says which photos are covers; for other lists the server has to be asked.
    static func addingStacks(to items: [TimelineItem], client: ImmichClient) async throws -> [TimelineItem] {
        var stacks: [PhotoStack] = []
        if items.count <= 5 {
            for item in items { stacks += try await client.fetchStacks(primaryAssetID: item.id) }
        } else {
            stacks = try await client.fetchStacks()
        }
        let byCover = Dictionary(stacks.map { ($0.primaryAssetId, $0) }, uniquingKeysWith: { $1 })
        return items.map { item in
            guard let stack = byCover[item.id] else { return item }
            var item = item
            item.stackID = stack.id
            item.stackCount = Set(visibleIDs(stack) + [item.id]).count
            return item
        }
    }

    private static func visibleIDs(_ stack: PhotoStack) -> [String] {
        stack.assets.filter { $0.effectiveVisibility == .timeline && $0.isTrashed != true }.map(\.id)
    }
}
