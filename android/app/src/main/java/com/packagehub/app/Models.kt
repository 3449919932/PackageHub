package com.packagehub.app

data class GitHubUser(
    val id: Long = 0,
    val login: String = "",
    val name: String? = null,
    val avatarUrl: String? = null,
    val htmlUrl: String? = null,
    val bio: String? = null,
    val publicRepos: Int? = null,
    val followers: Int? = null,
    val following: Int? = null
)

data class Repo(
    val id: Long = 0,
    val name: String = "",
    val fullName: String = "",
    val htmlUrl: String? = null,
    val description: String? = null,
    val isPrivate: Boolean = false,
    val updatedAt: String = "",
    val defaultBranch: String? = null,
    val stargazersCount: Int? = null,
    val forksCount: Int? = null,
    val language: String? = null
) {
    val owner: String get() = fullName.substringBefore("/", "")
    val repoName: String get() = fullName.substringAfter("/", name)
}

enum class AssetKind { APK, DEB, IPA, OTHER }

fun assetKind(filename: String): AssetKind {
    val lower = filename.lowercase()
    return when {
        lower.endsWith(".apk") -> AssetKind.APK
        lower.endsWith(".deb") -> AssetKind.DEB
        lower.endsWith(".ipa") -> AssetKind.IPA
        else -> AssetKind.OTHER
    }
}

data class ReleaseAsset(
    val id: Long = 0,
    val name: String = "",
    val label: String? = null,
    val size: Long = 0,
    val contentType: String? = null,
    val digest: String? = null,
    val downloadCount: Int? = null,
    val browserDownloadUrl: String? = null
) {
    /// GitHub 会规范化资产 name（中文/空格被改写），label 用来保留原始文件名展示。
    val displayName: String
        get() = label?.trim()?.takeIf { it.isNotEmpty() } ?: name

    val kind: AssetKind get() = assetKind(displayName)
    val expectedSha256: String?
        get() {
            val d = digest?.lowercase() ?: return null
            return if (d.startsWith("sha256:")) d.removePrefix("sha256:") else null
        }
}

data class Release(
    val id: Long = 0,
    val tagName: String = "",
    val name: String? = null,
    val draft: Boolean = false,
    val prerelease: Boolean = false,
    val createdAt: String = "",
    val publishedAt: String? = null,
    val body: String? = null,
    val assets: List<ReleaseAsset> = emptyList()
)

data class DeviceCodeInfo(
    val deviceCode: String,
    val userCode: String,
    val verificationUri: String,
    val expiresIn: Int,
    val interval: Int
)

sealed class DevicePollResult {
    data class Success(val token: String) : DevicePollResult()
    object Pending : DevicePollResult()
    object SlowDown : DevicePollResult()
    data class Failure(val message: String) : DevicePollResult()
}

data class RepoSource(
    val id: String,
    val label: String,
    val baseUrl: String
)

data class SourcePackage(
    val name: String,
    val version: String,
    val architecture: String,
    val filename: String,
    val sha256: String?,
    val description: String?,
    val section: String?,
    val fields: Map<String, String> = emptyMap()
) {
    val id: String get() = "$name|$version|$architecture|$filename"
}

data class RateLimitInfo(
    val limit: Int,
    val remaining: Int,
    val used: Int,
    val resetEpoch: Long
)

enum class DownloadStatus { RUNNING, DONE, FAILED }

data class DownloadState(
    val key: String,
    val fileName: String,
    val status: DownloadStatus,
    val progress: Float = 0f,
    val bytesRead: Long = 0,
    val totalBytes: Long = -1,
    val message: String? = null,
    val path: String? = null,
    val mime: String? = null
)

data class PublicTarget(
    val owner: String,
    val name: String,
    val repo: Repo? = null
)

data class LoginUiState(
    val loading: Boolean = false,
    val info: DeviceCodeInfo? = null,
    val error: String? = null
)

data class RepoContentItem(
    val name: String,
    val path: String,
    val type: String,
    val size: Long,
    val sha: String? = null
)

data class RepoFileContent(
    val path: String,
    val name: String,
    val sha: String?,
    val text: String,
    val size: Long
)

data class PublicDetail(
    val repo: Repo,
    val releases: List<Release>,
    val readme: String?,
    val contents: List<RepoContentItem>
)

data class DownloadResult(
    val bytes: Long,
    val sha256: String
)