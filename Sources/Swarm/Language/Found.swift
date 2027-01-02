/// One thing a search found in an app's own content.
@Generable public struct Found: Hashable {
    /// The app's own id for it.
    public var id: String
    public var title: String
    public var text: String
}
