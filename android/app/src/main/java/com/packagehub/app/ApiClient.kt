package com.packagehub.app

import android.util.Base64
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.GZIPInputStream

class ApiException(val statusCode: Int, message: String) : Exception(message)

object Api {
    const val API_BASE = "https://api.github.com"
    const val DEFAULT_CLIENT_ID = "Ov23li8DzZv6D6rMU7QP"

    var onRateLimit: ((RateLimitInfo) -> Unit)? = null

    data class HttpResult(
        val code: Int,
        val bytes: ByteArray,
        val headers: Map<String, String>
    ) {
        fun text(): String = String(bytes, Charsets.UTF_8)
    }

    private fun enc(value: String): String =
        URLEncoder.encode(value, "UTF-8").replace("+", "%20")

    private fun readAll(input: InputStream): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(32 * 1024)
        while (true) {
            val n = input.read(buf)
            if (n <= 0) break
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }

    private fun collectHeaders(conn: HttpURLConnection): Map<String, String> {
        val map = LinkedHashMap<String, String>()
        val fields = conn.headerFields ?: return map
        for ((key, values) in fields) {
            if (key.isNullOrBlank()) continue
            if (!values.isNullOrEmpty()) {
                map[key.lowercase(Locale.US)] = values.joinToString(", ")
            }
        }
        return map
    }

    /**
     * 手动跟随重定向：跳到其他域名时去掉 Authorization / Accept，
     * 这样私有仓库的 Release 资产 302 到对象存储后也能正常下载。
     */
    private fun openConnection(
        urlStr: String,
        method: String,
        headers: Map<String, String>,
        body: ByteArray?
    ): HttpURLConnection {
        var currentUrl = urlStr
        var currentMethod = method
        var currentBody = body
        val hdr = LinkedHashMap(headers)
        var redirects = 0
        while (true) {
            val conn = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                requestMethod = currentMethod
                connectTimeout = 20_000
                readTimeout = 60_000
                instanceFollowRedirects = false
                useCaches = false
            }
            hdr.forEach { (k, v) -> conn.setRequestProperty(k, v) }
            if (currentBody != null && (currentMethod == "POST" || currentMethod == "PUT")) {
                conn.doOutput = true
                conn.outputStream.use { it.write(currentBody) }
            }
            val code = conn.responseCode
            if (code in 301..308 && currentMethod == "GET") {
                val location = conn.getHeaderField("Location")
                conn.disconnect()
                if (location.isNullOrBlank()) throw ApiException(code, "重定向缺少目标地址")
                val nextUrl = URL(URL(currentUrl), location).toString()
                if (URI(nextUrl).host != URI(currentUrl).host) {
                    hdr.remove("Authorization")
                    hdr.remove("authorization")
                    hdr.remove("Accept")
                    hdr.remove("accept")
                }
                currentUrl = nextUrl
                redirects += 1
                if (redirects > 6) throw ApiException(code, "重定向次数过多")
                continue
            }
            return conn
        }
    }

    private fun httpRequest(
        url: String,
        method: String = "GET",
        headers: Map<String, String> = emptyMap(),
        body: ByteArray? = null
    ): HttpResult {
        val conn = openConnection(url, method, headers, body)
        try {
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: ByteArrayInputStream(ByteArray(0)))
            val bytes = stream.use { readAll(it) }
            return HttpResult(code, bytes, collectHeaders(conn))
        } finally {
            conn.disconnect()
        }
    }

    private fun gitHubHeaders(token: String?, accept: String? = null): Map<String, String> {
        val h = LinkedHashMap<String, String>()
        h["Accept"] = accept ?: "application/vnd.github+json"
        h["X-GitHub-Api-Version"] = "2022-11-28"
        h["User-Agent"] = "PackageHub-Android"
        if (!token.isNullOrBlank()) h["Authorization"] = "Bearer $token"
        return h
    }

    private fun notifyRateLimit(headers: Map<String, String>) {
        val remaining = headers["x-ratelimit-remaining"]?.toIntOrNull() ?: return
        val limit = headers["x-ratelimit-limit"]?.toIntOrNull() ?: 5000
        val used = headers["x-ratelimit-used"]?.toIntOrNull() ?: maxOf(0, limit - remaining)
        val reset = headers["x-ratelimit-reset"]?.toLongOrNull()
            ?: (System.currentTimeMillis() / 1000L + 3600L)
        onRateLimit?.invoke(RateLimitInfo(limit = limit, remaining = remaining, used = used, resetEpoch = reset))
    }

    private fun errorMessage(res: HttpResult): String {
        try {
            val obj = JSONObject(res.text())
            val msg = obj.optString("message")
            if (msg.isNotBlank()) return msg
        } catch (_: Exception) {
        }
        return when (res.code) {
            404 -> "资源不存在（404）"
            403 -> "请求被拒绝（403）"
            else -> "请求失败（HTTP ${res.code}）"
        }
    }

    private suspend fun apiGet(
        pathOrUrl: String,
        token: String?,
        accept: String? = null,
        allow404: Boolean = false
    ): HttpResult = withContext(Dispatchers.IO) {
        val url = if (pathOrUrl.startsWith("http")) pathOrUrl else API_BASE + pathOrUrl
        val res = try {
            httpRequest(url, headers = gitHubHeaders(token, accept))
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            throw e
        } catch (e: Exception) {
            throw ApiException(0, "网络错误：${e.message ?: e.javaClass.simpleName}")
        }
        notifyRateLimit(res.headers)
        if (allow404 && res.code == 404) return@withContext res
        when (res.code) {
            in 200..299 -> return@withContext res
            401 -> throw ApiException(401, "GitHub 登录已失效（401），请重新登录")
            403, 429 -> {
                if (res.headers["x-ratelimit-remaining"] == "0") {
                    val reset = res.headers["x-ratelimit-reset"]?.toLongOrNull()
                    val suffix = reset?.let { "，重置于 ${formatResetTime(it)}" } ?: ""
                    throw ApiException(res.code, "已触发 GitHub 限流$suffix")
                }
                throw ApiException(res.code, errorMessage(res))
            }
            else -> throw ApiException(res.code, errorMessage(res))
        }
    }

    private fun JSONObject.nullableString(key: String): String? {
        if (!has(key) || isNull(key)) return null
        val v = optString(key, "")
        return v.ifEmpty { null }
    }

    private fun JSONObject.nullableInt(key: String): Int? {
        if (!has(key) || isNull(key)) return null
        return optInt(key)
    }

    private fun parseUser(o: JSONObject): GitHubUser = GitHubUser(
        id = o.optLong("id"),
        login = o.optString("login"),
        name = o.nullableString("name"),
        avatarUrl = o.nullableString("avatar_url"),
        htmlUrl = o.nullableString("html_url"),
        bio = o.nullableString("bio"),
        publicRepos = o.nullableInt("public_repos"),
        followers = o.nullableInt("followers"),
        following = o.nullableInt("following")
    )

    private fun parseRepo(o: JSONObject): Repo = Repo(
        id = o.optLong("id"),
        name = o.optString("name"),
        fullName = o.optString("full_name"),
        htmlUrl = o.nullableString("html_url"),
        description = o.nullableString("description"),
        isPrivate = o.optBoolean("private", false),
        updatedAt = o.optString("updated_at"),
        defaultBranch = o.nullableString("default_branch"),
        stargazersCount = o.nullableInt("stargazers_count"),
        forksCount = o.nullableInt("forks_count"),
        language = o.nullableString("language")
    )

    private fun parseAsset(o: JSONObject): ReleaseAsset = ReleaseAsset(
        id = o.optLong("id"),
        name = o.optString("name"),
        label = o.nullableString("label"),
        size = o.optLong("size"),
        contentType = o.nullableString("content_type"),
        digest = o.nullableString("digest"),
        downloadCount = o.nullableInt("download_count"),
        browserDownloadUrl = o.nullableString("browser_download_url")
    )

    private fun parseRelease(o: JSONObject): Release {
        val assetsArr = o.optJSONArray("assets") ?: JSONArray()
        val assets = ArrayList<ReleaseAsset>(assetsArr.length())
        for (i in 0 until assetsArr.length()) {
            val a = assetsArr.optJSONObject(i) ?: continue
            assets.add(parseAsset(a))
        }
        return Release(
            id = o.optLong("id"),
            tagName = o.optString("tag_name"),
            name = o.nullableString("name"),
            draft = o.optBoolean("draft", false),
            prerelease = o.optBoolean("prerelease", false),
            createdAt = o.optString("created_at"),
            publishedAt = o.nullableString("published_at"),
            body = o.nullableString("body"),
            assets = assets
        )
    }

    suspend fun currentUser(token: String): GitHubUser {
        val res = apiGet("/user", token)
        return parseUser(JSONObject(res.text()))
    }

    suspend fun repos(token: String, page: Int, perPage: Int = 100): Pair<List<Repo>, Int?> {
        val res = apiGet(
            "/user/repos?affiliation=owner&visibility=all&sort=updated&per_page=$perPage&page=$page",
            token
        )
        val arr = JSONArray(res.text())
        val items = ArrayList<Repo>(arr.length())
        for (i in 0 until arr.length()) {
            items.add(parseRepo(arr.getJSONObject(i)))
        }
        val hasNext = res.headers["link"]?.contains("rel=\"next\"") == true
        return items to if (hasNext) page + 1 else null
    }

    suspend fun searchRepos(
        token: String?,
        query: String,
        page: Int = 1,
        perPage: Int = 30
    ): Pair<List<Repo>, Int?> {
        val res = apiGet("/search/repositories?q=${enc(query)}&per_page=$perPage&page=$page", token)
        val obj = JSONObject(res.text())
        val arr = obj.optJSONArray("items") ?: JSONArray()
        val items = ArrayList<Repo>(arr.length())
        for (i in 0 until arr.length()) {
            items.add(parseRepo(arr.getJSONObject(i)))
        }
        val total = obj.optInt("total_count", items.size)
        val hasNext = page * perPage < total && items.isNotEmpty()
        return items to if (hasNext) page + 1 else null
    }

    suspend fun starredRepos(token: String, page: Int, perPage: Int = 100): Pair<List<Repo>, Int?> {
        val res = apiGet(
            "/user/starred?sort=created&direction=desc&per_page=$perPage&page=$page",
            token
        )
        val arr = JSONArray(res.text())
        val items = ArrayList<Repo>(arr.length())
        for (i in 0 until arr.length()) {
            items.add(parseRepo(arr.getJSONObject(i)))
        }
        val hasNext = res.headers["link"]?.contains("rel=\"next\"") == true
        return items to if (hasNext) page + 1 else null
    }

    suspend fun isRepoStarred(token: String?, owner: String, repo: String): Boolean {
        val res = apiGet("/user/starred/${enc(owner)}/${enc(repo)}", token, allow404 = true)
        return res.code in 200..299
    }

    suspend fun setRepoStarred(token: String, owner: String, repo: String, starred: Boolean) {
        withContext(Dispatchers.IO) {
            val url = "$API_BASE/user/starred/${enc(owner)}/${enc(repo)}"
            val res = try {
                httpRequest(
                    url = url,
                    method = if (starred) "PUT" else "DELETE",
                    headers = gitHubHeaders(token),
                    body = if (starred) ByteArray(0) else null
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: ApiException) {
                throw e
            } catch (e: Exception) {
                throw ApiException(0, "网络错误：${e.message ?: e.javaClass.simpleName}")
            }
            notifyRateLimit(res.headers)
            when (res.code) {
                in 200..299 -> Unit
                401 -> throw ApiException(401, "GitHub 登录已失效（401），请重新登录")
                404 -> throw ApiException(404, "仓库不存在或无权访问（404）")
                else -> throw ApiException(res.code, errorMessage(res))
            }
        }
    }

    suspend fun repoByFullName(token: String?, owner: String, repo: String): Repo {
        val res = apiGet("/repos/${enc(owner)}/${enc(repo)}", token)
        return parseRepo(JSONObject(res.text()))
    }

    suspend fun releases(token: String?, owner: String, repo: String): List<Release> {
        val res = apiGet("/repos/${enc(owner)}/${enc(repo)}/releases?per_page=100", token)
        val arr = JSONArray(res.text())
        val list = ArrayList<Release>(arr.length())
        for (i in 0 until arr.length()) {
            list.add(parseRelease(arr.getJSONObject(i)))
        }
        return list
    }

    suspend fun releaseByTag(token: String?, owner: String, repo: String, tag: String): Release? {
        val res = apiGet("/repos/${enc(owner)}/${enc(repo)}/releases/tags/${enc(tag)}", token, allow404 = true)
        if (res.code == 404) return null
        return parseRelease(JSONObject(res.text()))
    }

    suspend fun readme(token: String?, owner: String, repo: String): String? {
        val res = apiGet(
            "/repos/${enc(owner)}/${enc(repo)}/readme",
            token,
            accept = "application/vnd.github.raw+json",
            allow404 = true
        )
        if (res.code == 404) return null
        return res.text()
    }

    suspend fun contents(
        token: String?,
        owner: String,
        repo: String,
        path: String = "",
        ref: String? = null
    ): List<RepoContentItem> {
        val encodedPath = if (path.isBlank()) "" else "/" + path.split("/").joinToString("/") { enc(it) }
        val query = if (ref.isNullOrBlank()) "" else "?ref=${enc(ref)}"
        val res = apiGet(
            "/repos/${enc(owner)}/${enc(repo)}/contents$encodedPath$query",
            token,
            allow404 = true
        )
        if (res.code == 404) return emptyList()
        val text = res.text().trim()
        if (!text.startsWith("[")) return emptyList()
        val arr = JSONArray(text)
        val list = ArrayList<RepoContentItem>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            list.add(
                RepoContentItem(
                    name = o.optString("name"),
                    path = o.optString("path"),
                    type = o.optString("type"),
                    size = o.optLong("size"),
                    sha = o.nullableString("sha")
                )
            )
        }
        return list
    }

    private suspend fun apiWrite(
        method: String,
        pathOrUrl: String,
        token: String,
        body: JSONObject
    ): HttpResult = withContext(Dispatchers.IO) {
        val url = if (pathOrUrl.startsWith("http")) pathOrUrl else API_BASE + pathOrUrl
        val headers = gitHubHeaders(token).toMutableMap().apply { put("Content-Type", "application/json") }
        val res = try {
            httpRequest(url, method, headers, body.toString().toByteArray(Charsets.UTF_8))
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            throw e
        } catch (e: Exception) {
            throw ApiException(0, "网络错误：${e.message ?: e.javaClass.simpleName}")
        }
        notifyRateLimit(res.headers)
        when (res.code) {
            in 200..299 -> return@withContext res
            401 -> throw ApiException(401, "GitHub 登录已失效（401），请重新登录")
            else -> throw ApiException(res.code, errorMessage(res))
        }
    }

    private fun encodePath(path: String): String =
        path.split("/").filter { it.isNotEmpty() }.joinToString("/") { enc(it) }

    suspend fun getFileContent(
        token: String?,
        owner: String,
        repo: String,
        path: String,
        ref: String? = null
    ): RepoFileContent? {
        val encodedPath = encodePath(path)
        val query = if (ref.isNullOrBlank()) "" else "?ref=${enc(ref)}"
        val res = apiGet(
            "/repos/${enc(owner)}/${enc(repo)}/contents/$encodedPath$query",
            token,
            allow404 = true
        )
        if (res.code == 404) return null
        val rawText = res.text().trim()
        if (!rawText.startsWith("{")) return null
        val o = JSONObject(rawText)
        val name = o.optString("name").ifBlank { path.substringAfterLast('/') }
        val sha = o.nullableString("sha")
        val size = o.optLong("size", 0)
        val encoded = o.optString("content", "").replace("\n", "").replace("\r", "")
        if (encoded.isNotBlank()) {
            val bytes = try {
                Base64.decode(encoded, Base64.DEFAULT)
            } catch (_: Exception) {
                ByteArray(0)
            }
            return RepoFileContent(
                path = path,
                name = name,
                sha = sha,
                text = String(bytes, Charsets.UTF_8),
                size = size.coerceAtLeast(bytes.size.toLong())
            )
        }
        val raw = apiGet(
            "/repos/${enc(owner)}/${enc(repo)}/contents/$encodedPath$query",
            token,
            accept = "application/vnd.github.raw+json"
        )
        return RepoFileContent(
            path = path,
            name = name,
            sha = sha,
            text = raw.text(),
            size = size.coerceAtLeast(raw.bytes.size.toLong())
        )
    }

    suspend fun putFile(
        token: String,
        owner: String,
        repo: String,
        path: String,
        content: String,
        message: String,
        sha: String? = null
    ) {
        val body = JSONObject()
            .put("message", message)
            .put("content", Base64.encodeToString(content.toByteArray(Charsets.UTF_8), Base64.NO_WRAP))
        if (!sha.isNullOrBlank()) body.put("sha", sha)
        apiWrite(
            "PUT",
            "/repos/${enc(owner)}/${enc(repo)}/contents/${encodePath(path)}",
            token,
            body
        )
    }

    suspend fun updateRepo(
        token: String,
        owner: String,
        repo: String,
        description: String?
    ): Repo {
        val body = JSONObject().put("description", description ?: JSONObject.NULL)
        val res = apiWrite("PATCH", "/repos/${enc(owner)}/${enc(repo)}", token, body)
        return parseRepo(JSONObject(res.text()))
    }

    // MARK: Device Flow

    suspend fun requestDeviceCode(clientId: String): DeviceCodeInfo = withContext(Dispatchers.IO) {
        try {
            val body = JSONObject()
                .put("client_id", clientId)
                .put("scope", "repo workflow delete_repo")
                .toString()
                .toByteArray(Charsets.UTF_8)
            val headers = mapOf(
                "Accept" to "application/json",
                "Content-Type" to "application/json",
                "User-Agent" to "PackageHub-Android",
                "Cache-Control" to "no-cache"
            )
            val res = httpRequest("https://github.com/login/device/code", "POST", headers, body)
            if (res.code !in 200..299) {
                throw ApiException(res.code, "申请设备码失败（HTTP ${res.code}），请检查 Client ID 以及 Enable Device Flow 是否开启")
            }
            val o = JSONObject(res.text())
            DeviceCodeInfo(
                deviceCode = o.optString("device_code"),
                userCode = o.optString("user_code"),
                verificationUri = o.optString("verification_uri").ifBlank { "https://github.com/login/device" },
                expiresIn = o.optInt("expires_in", 900),
                interval = o.optInt("interval", 5)
            )
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            throw e
        } catch (e: Exception) {
            throw ApiException(0, "网络错误：${e.message ?: e.javaClass.simpleName}")
        }
    }

    suspend fun pollDeviceToken(clientId: String, deviceCode: String): DevicePollResult = withContext(Dispatchers.IO) {
        try {
            val body = JSONObject()
                .put("client_id", clientId)
                .put("device_code", deviceCode)
                .put("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
                .toString()
                .toByteArray(Charsets.UTF_8)
            val headers = mapOf(
                "Accept" to "application/json",
                "Content-Type" to "application/json",
                "User-Agent" to "PackageHub-Android"
            )
            val res = httpRequest("https://github.com/login/oauth/access_token", "POST", headers, body)
            if (res.code !in 200..299) {
                return@withContext DevicePollResult.Failure("轮询失败（HTTP ${res.code}）")
            }
            val o = JSONObject(res.text())
            val accessToken = o.nullableString("access_token")
            if (!accessToken.isNullOrEmpty()) return@withContext DevicePollResult.Success(accessToken)
            when (o.optString("error")) {
                "authorization_pending" -> DevicePollResult.Pending
                "slow_down" -> DevicePollResult.SlowDown
                "expired_token" -> DevicePollResult.Failure("验证码已过期（约 15 分钟），请重新发起登录")
                "access_denied" -> DevicePollResult.Failure("你已取消授权")
                else -> {
                    val desc = o.optString("error_description").ifBlank { o.optString("error", "unknown") }
                    DevicePollResult.Failure("授权失败：$desc")
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            DevicePollResult.Failure("网络错误：${e.message ?: e.javaClass.simpleName}")
        }
    }

    // MARK: Software sources

    suspend fun fetchPackages(baseUrl: String): List<SourcePackage> = withContext(Dispatchers.IO) {
        val base = normalizeBaseUrl(baseUrl)
        val headers = mapOf("User-Agent" to "PackageHub-Android")
        val plain = try {
            httpRequest("$base/Packages", headers = headers)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            throw ApiException(0, "网络错误：${e.message ?: e.javaClass.simpleName}")
        }
        if (plain.code == 200) return@withContext parsePackages(plain.text())
        if (plain.code == 404) {
            val gz = try {
                httpRequest("$base/Packages.gz", headers = headers)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                throw ApiException(0, "网络错误：${e.message ?: e.javaClass.simpleName}")
            }
            if (gz.code != 200) throw ApiException(404, "找不到 Packages 或 Packages.gz（404）")
            val unzipped = try {
                GZIPInputStream(ByteArrayInputStream(gz.bytes)).use { readAll(it) }
            } catch (e: Exception) {
                throw ApiException(0, "Packages.gz 解压失败：${e.message}")
            }
            return@withContext parsePackages(String(unzipped, Charsets.UTF_8))
        }
        throw ApiException(plain.code, "软件源返回 HTTP ${plain.code}")
    }

    fun parsePackages(text: String): List<SourcePackage> {
        val normalized = text.replace("\r\n", "\n").replace('\r', '\n')
        val result = ArrayList<SourcePackage>()
        val block = ArrayList<String>()
        for (line in normalized.split("\n")) {
            if (line.trim().isEmpty()) {
                parsePackageBlock(block)?.let { result.add(it) }
                block.clear()
            } else {
                block.add(line)
            }
        }
        parsePackageBlock(block)?.let { result.add(it) }
        return result
    }

    private fun parsePackageBlock(lines: List<String>): SourcePackage? {
        if (lines.isEmpty()) return null
        val fields = LinkedHashMap<String, String>()
        var currentKey: String? = null
        for (line in lines) {
            if (line.startsWith(" ") || line.startsWith("\t")) {
                val key = currentKey ?: continue
                val part = line.trim()
                val old = fields[key].orEmpty()
                fields[key] = if (old.isEmpty()) part else old + "\n" + part
                continue
            }
            val colon = line.indexOf(':')
            if (colon <= 0) continue
            val key = line.substring(0, colon).trim().lowercase(Locale.US)
            val value = line.substring(colon + 1).trim()
            if (key.isNotEmpty()) {
                fields[key] = value
                currentKey = key
            }
        }
        val name = fields["package"] ?: return null
        val version = fields["version"] ?: return null
        return SourcePackage(
            name = name,
            version = version,
            architecture = fields["architecture"] ?: "iphoneos-arm64",
            filename = fields["filename"] ?: "",
            sha256 = fields["sha256"],
            description = fields["description"],
            section = fields["section"],
            fields = fields
        )
    }

    // MARK: Downloads

    fun releaseAssetDownloadHeaders(token: String?): Map<String, String> {
        val h = LinkedHashMap<String, String>()
        h["Accept"] = "application/octet-stream"
        h["User-Agent"] = "PackageHub-Android"
        if (!token.isNullOrBlank()) h["Authorization"] = "Bearer $token"
        return h
    }

    private class RangeNotSupported(message: String) : Exception(message)

    private data class RangeProbe(val url: String, val total: Long)

    private const val RANGE_THRESHOLD = 1_500_000L
    private const val RANGE_CONNECTIONS = 4
    private const val PROGRESS_INTERVAL_NS = 200_000_000L

    private fun withIdentityEncoding(headers: Map<String, String>): Map<String, String> {
        val h = LinkedHashMap(headers)
        if (h.keys.none { it.equals("Accept-Encoding", ignoreCase = true) }) {
            h["Accept-Encoding"] = "identity"
        }
        return h
    }

    private fun parseContentRangeTotal(value: String?): Long? {
        if (value.isNullOrBlank()) return null
        val slash = value.lastIndexOf('/')
        if (slash < 0 || slash == value.lastIndex) return null
        return value.substring(slash + 1).trim().toLongOrNull()
    }

    /**
     * 下载 Release 资产时探测 GitHub 的 302 目标是否支持 Range。
     * 国内直连 GitHub CDN 单连接常被限速，支持时分 4 段并发拉取。
     */
    private fun probeRangeSupport(url: String, headers: Map<String, String>): RangeProbe? {
        var conn: HttpURLConnection? = null
        return try {
            val probeHeaders = LinkedHashMap(headers)
            probeHeaders["Range"] = "bytes=0-0"
            conn = openConnection(url, "GET", probeHeaders, null)
            if (conn.responseCode != 206) return null
            val total = parseContentRangeTotal(conn.getHeaderField("Content-Range")) ?: return null
            if (total < RANGE_THRESHOLD) return null
            RangeProbe(conn.url.toString(), total)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun verifyAndCommit(
        tmp: File,
        dest: File,
        expectedSha256: String?,
        verify: Boolean
    ): DownloadResult {
        val digest = MessageDigest.getInstance("SHA-256")
        var hashed = 0L
        tmp.inputStream().use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                digest.update(buf, 0, n)
                hashed += n
            }
        }
        val hash = digest.digest().joinToString("") { String.format("%02x", it) }
        if (verify && !expectedSha256.isNullOrBlank() && !expectedSha256.equals(hash, ignoreCase = true)) {
            tmp.delete()
            throw ApiException(0, "SHA256 校验失败，文件可能已损坏")
        }
        if (dest.exists()) dest.delete()
        if (!tmp.renameTo(dest)) {
            tmp.copyTo(dest, overwrite = true)
            tmp.delete()
        }
        return DownloadResult(bytes = hashed, sha256 = hash)
    }

    private fun downloadRange(
        originalUrl: String,
        probe: RangeProbe,
        headers: Map<String, String>,
        dest: File,
        tmp: File,
        expectedSha256: String?,
        verify: Boolean,
        onProgress: (Long, Long) -> Unit
    ): DownloadResult {
        val total = probe.total
        val sameHost = try {
            URI(probe.url).host == URI(originalUrl).host
        } catch (_: Exception) {
            false
        }
        val chunkHeaders = LinkedHashMap<String, String>()
        if (sameHost) {
            chunkHeaders.putAll(headers)
        } else {
            chunkHeaders["User-Agent"] = headers["User-Agent"] ?: "PackageHub-Android"
        }
        chunkHeaders["Accept-Encoding"] = "identity"

        tmp.parentFile?.let { dir ->
            if (!dir.exists() && !dir.mkdirs()) throw ApiException(0, "无法创建下载目录：${dir.absolutePath}")
        }
        if (tmp.exists()) tmp.delete()
        RandomAccessFile(tmp, "rw").use { it.setLength(total) }

        val chunkSize = (total + RANGE_CONNECTIONS - 1) / RANGE_CONNECTIONS
        val pool = Executors.newFixedThreadPool(RANGE_CONNECTIONS)
        val readTotal = AtomicLong(0)
        val lastPublish = AtomicLong(0)
        val publish: (Boolean) -> Unit = { force ->
            val now = System.nanoTime()
            val prev = lastPublish.get()
            if (force || now - prev >= PROGRESS_INTERVAL_NS) {
                if (lastPublish.compareAndSet(prev, now)) {
                    onProgress(readTotal.get(), total)
                }
            }
        }

        try {
            val futures = ArrayList<java.util.concurrent.Future<*>>(RANGE_CONNECTIONS)
            for (i in 0 until RANGE_CONNECTIONS) {
                val start = i.toLong() * chunkSize
                if (start >= total) break
                val end = minOf(total - 1, start + chunkSize - 1)
                futures.add(pool.submit {
                    var attempt = 0
                    while (true) {
                        var localRead = 0L
                        var conn: HttpURLConnection? = null
                        try {
                            val reqHeaders = LinkedHashMap(chunkHeaders)
                            reqHeaders["Range"] = "bytes=$start-$end"
                            conn = openConnection(probe.url, "GET", reqHeaders, null)
                            val code = conn.responseCode
                            if (code != 206) throw RangeNotSupported("HTTP $code")
                            RandomAccessFile(tmp, "rw").use { raf ->
                                raf.seek(start)
                                conn.inputStream.use { input ->
                                    val buf = ByteArray(64 * 1024)
                                    while (true) {
                                        val n = input.read(buf)
                                        if (n <= 0) break
                                        raf.write(buf, 0, n)
                                        localRead += n
                                        readTotal.addAndGet(n.toLong())
                                        publish(false)
                                    }
                                }
                            }
                            return@submit
                        } catch (e: Exception) {
                            if (localRead > 0) readTotal.addAndGet(-localRead)
                            attempt += 1
                            if (e is RangeNotSupported || attempt >= 2) throw e
                            try {
                                Thread.sleep(400L * attempt)
                            } catch (ie: InterruptedException) {
                                Thread.currentThread().interrupt()
                                throw ie
                            }
                        } finally {
                            conn?.disconnect()
                        }
                    }
                })
            }
            for (f in futures) {
                try {
                    f.get()
                } catch (e: ExecutionException) {
                    throw e.cause ?: e
                }
            }
            publish(true)
        } finally {
            pool.shutdownNow()
            try { pool.awaitTermination(1, TimeUnit.SECONDS) } catch (_: InterruptedException) {}
        }

        if (verify && tmp.length() != total) {
            tmp.delete()
            throw ApiException(0, "分段下载大小不一致：期望 $total，实际 ${tmp.length()}")
        }
        return verifyAndCommit(tmp, dest, expectedSha256, verify)
    }

    private fun downloadSingle(
        url: String,
        headers: Map<String, String>,
        dest: File,
        tmp: File,
        expectedSha256: String?,
        verify: Boolean,
        onProgress: (Long, Long) -> Unit
    ): DownloadResult {
        val conn = try {
            openConnection(url, "GET", headers, null)
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            throw e
        } catch (e: Exception) {
            throw ApiException(0, "网络错误：${e.message ?: e.javaClass.simpleName}")
        }
        try {
            val code = conn.responseCode
            if (code !in 200..299) throw ApiException(code, "下载失败（HTTP $code）")
            val total = conn.contentLengthLong
            val digest = MessageDigest.getInstance("SHA-256")
            var read = 0L
            dest.parentFile?.let { dir ->
                if (!dir.exists() && !dir.mkdirs()) {
                    throw ApiException(0, "无法创建下载目录：${dir.absolutePath}")
                }
            }
            if (tmp.exists()) tmp.delete()
            var lastPublish = 0L
            conn.inputStream.use { input ->
                FileOutputStream(tmp).use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        digest.update(buf, 0, n)
                        read += n
                        val now = System.nanoTime()
                        if (now - lastPublish >= PROGRESS_INTERVAL_NS) {
                            lastPublish = now
                            onProgress(read, total)
                        }
                    }
                }
            }
            onProgress(read, total)
            val hash = digest.digest().joinToString("") { String.format("%02x", it) }
            if (verify && !expectedSha256.isNullOrBlank() && !expectedSha256.equals(hash, ignoreCase = true)) {
                tmp.delete()
                throw ApiException(0, "SHA256 校验失败，文件可能已损坏")
            }
            if (dest.exists()) dest.delete()
            if (!tmp.renameTo(dest)) {
                tmp.copyTo(dest, overwrite = true)
                tmp.delete()
            }
            return DownloadResult(bytes = read, sha256 = hash)
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            throw e
        } catch (e: Exception) {
            throw ApiException(0, "下载中断：${e.message ?: e.javaClass.simpleName}")
        } finally {
            conn.disconnect()
        }
    }

    suspend fun downloadToFile(
        url: String,
        headers: Map<String, String>,
        dest: File,
        expectedSha256: String?,
        verify: Boolean,
        onProgress: (Long, Long) -> Unit
    ): DownloadResult = withContext(Dispatchers.IO) {
        val requestHeaders = withIdentityEncoding(headers)
        dest.parentFile?.let { dir ->
            if (!dir.exists() && !dir.mkdirs()) {
                throw ApiException(0, "无法创建下载目录：${dir.absolutePath}")
            }
        }
        val tmp = File(dest.absolutePath + ".part")
        if (tmp.exists()) tmp.delete()

        val probe = probeRangeSupport(url, requestHeaders)
        if (probe != null) {
            try {
                return@withContext downloadRange(
                    url, probe, requestHeaders, dest, tmp, expectedSha256, verify, onProgress
                )
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // 分段不可用时退回原来的单连接下载
                if (tmp.exists()) tmp.delete()
            }
        }
        return@withContext downloadSingle(url, requestHeaders, dest, tmp, expectedSha256, verify, onProgress)
    }
}