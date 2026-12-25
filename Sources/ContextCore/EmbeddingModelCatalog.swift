import Foundation

/// Published MiniLM asset coordinates for download-on-demand delivery.
///
/// The compiled model is **not** bundled with Swarm (a ~43 MB `.mlpackage`
/// would dominate the package), and **no default model is published yet**.
/// ``SemanticEmbeddingAvailability/ensureModelAvailable(configuration:progressHandler:)``
/// downloads, verifies, and compiles a model into Application Support when its
/// configuration names your own source URL and SHA-256.
///
/// ## Publishing target
///
/// At release time, attach `minilm-l6-v2.mlpackage.zip` to a GitHub release
/// whose tag matches ``releaseTag`` on `https://github.com/christopherkarani/Swarm`,
/// then replace ``expectedSHA256`` with the SHA-256 of that zip. See
/// `docs/release/release-checklist.md`.
public enum EmbeddingModelCatalog: Sendable {
    /// GitHub release tag that hosts the MiniLM asset.
    ///
    /// Publishing target — create this release (or attach the asset to the
    /// current Swarm tag) when cutting a release that should serve embeddings.
    public static let releaseTag = "embedding-minilm-l6-v2"

    /// File name of the GitHub release asset (zip of the `.mlpackage`).
    public static let assetFileName = "minilm-l6-v2.mlpackage.zip"

    /// Default download URL. **Publishing target** — 404 until the asset is attached.
    public static let defaultSourceURL = URL(
        string: "https://github.com/christopherkarani/Swarm/releases/download/\(releaseTag)/\(assetFileName)"
    )!

    /// Pinned SHA-256 of the published release asset bytes (lowercase hex).
    ///
    /// Placeholder until the first asset is published. Until then,
    /// `ensureModelAvailable()` throws without a download unless the caller
    /// supplies a digest. Update this constant in the same release that attaches
    /// the asset.
    public static let expectedSHA256 = placeholderSHA256

    /// Stands for "no digest": no download can match it.
    static let placeholderSHA256 = String(repeating: "0", count: 64)

    /// How to get real embeddings, for warnings and errors.
    static var setupAdvice: String {
        guard expectedSHA256 == placeholderSHA256 else {
            return "Call SemanticEmbeddingAvailability.ensureModelAvailable() to download the MiniLM model, "
                + "or set downloadsEmbeddingModelAutomatically on the memory configuration."
        }
        return "Swarm has not published a default model yet, so SemanticEmbeddingAvailability.ensureModelAvailable() "
            + "needs an EmbeddingModelDeliveryConfiguration with your own sourceURL and its SHA-256 as expectedSHA256. "
            + "You can also bundle minilm-l6-v2.mlpackage or inject an EmbeddingProvider."
    }

    /// Compiled model directory name stored under the cache root.
    public static let compiledModelDirectoryName = "minilm-l6-v2.mlmodelc"

    /// Sidecar file recording the SHA-256 of the asset that produced the cache.
    public static let hashSidecarFileName = "minilm-l6-v2.sha256"

    /// Default compiled-model cache: `~/Library/Application Support/Swarm/Embeddings/`.
    public static var defaultCacheDirectory: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return root.appendingPathComponent("Swarm/Embeddings", isDirectory: true)
    }
}
