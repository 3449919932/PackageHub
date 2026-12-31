package com.packagehub.app

import android.app.Application
import android.content.Context
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.UUID

class AppViewModel(application: Application) : AndroidViewModel(application) {
    private val prefs = application.getSharedPreferences("packagehub_prefs", Context.MODE_PRIVATE)

    // ---------- 登录状态 ----------
    private val _token = MutableStateFlow(prefs.getString("token", null))
    val token: StateFlow<String?> = _token.asStateFlow()

    private val _user = MutableStateFlow(loadCachedUser())
    val user: StateFlow<GitHubUser?> = _user.asStateFlow()

    private val _loginState = MutableStateFlow(LoginUiState())
    val loginState: StateFlow<LoginUiState> = _loginState.asStateFlow()

    private val _clientId = MutableStateFlow(prefs.getString("oauth_client_id", "").orEmpty())
    val clientId: StateFlow<String> = _clientId.asStateFlow()

    private var loginJob: Job? = null

    val effectiveClientId: String
        get() = _clientId.value.trim().ifBlank { Api.DEFAULT_CLIENT_ID }

    // ---------- 设置 ----------
    private val _showRateLimit = MutableStateFlow(prefs.getBoolean("show_rate_limit", true))
    val showRateLimit: StateFlow<Boolean> = _showRateLimit.asStateFlow()

    private val _autoVerify = MutableStateFlow(prefs.getBoolean("auto_verify", true))
    val autoVerify: StateFlow<Boolean> = _autoVerify.asStateFlow()

    private val _rateLimit = MutableStateFlow<RateLimitInfo?>(null)
    val rateLimit: StateFlow<RateLimitInfo?> = _rateLimit.asStateFlow()

    private val _appLockEnabled = MutableStateFlow(prefs.getBoolean("app_lock_enabled", false))
    val appLockEnabled: StateFlow<Boolean> = _appLockEnabled.asStateFlow()

    // ---------- 我的项目 ----------
    private val _repos = MutableStateFlow<List<Repo>>(emptyList())
    val repos: StateFlow<List<Repo>> = _repos.asStateFlow()

    private val _reposLoading = MutableStateFlow(false)
    val reposLoading: StateFlow<Boolean> = _reposLoading.asStateFlow()

    private val _reposLoadingMore = MutableStateFlow(false)
    val reposLoadingMore: StateFlow<Boolean> = _reposLoadingMore.asStateFlow()

    private val _reposError = MutableStateFlow<String?>(null)
    val reposError: StateFlow<String?> = _reposError.asStateFlow()

    private val _reposLoaded = MutableStateFlow(false)
    val reposLoaded: StateFlow<Boolean> = _reposLoaded.asStateFlow()

    private val _reposNextPage = MutableStateFlow<Int?>(null)
    val reposNextPage: StateFlow<Int?> = _reposNextPage.asStateFlow()

    // ---------- 软件源 ----------
    private val _sources = MutableStateFlow<List<RepoSource>>(emptyList())
    val sources: StateFlow<List<RepoSource>> = _sources.asStateFlow()

    // ---------- 发现开源 ----------
    private val _exploreQuery = MutableStateFlow("")
    val exploreQuery: StateFlow<String> = _exploreQuery.asStateFlow()

    private val _exploreResults = MutableStateFlow<List<Repo>>(emptyList())
    val exploreResults: StateFlow<List<Repo>> = _exploreResults.asStateFlow()

    private val _exploreLoading = MutableStateFlow(false)
    val exploreLoading: StateFlow<Boolean> = _exploreLoading.asStateFlow()

    private val _exploreError = MutableStateFlow<String?>(null)
    val exploreError: StateFlow<String?> = _exploreError.asStateFlow()

    private val _exploreLoaded = MutableStateFlow(false)
    val exploreLoaded: StateFlow<Boolean> = _exploreLoaded.asStateFlow()

    private val _exploreNextPage = MutableStateFlow<Int?>(null)
    val exploreNextPage: StateFlow<Int?> = _exploreNextPage.asStateFlow()

    private var exploreJob: Job? = null

    // ---------- 我的收藏（GitHub Star） ----------
    private val _starred = MutableStateFlow<List<Repo>>(emptyList())
    val starred: StateFlow<List<Repo>> = _starred.asStateFlow()

    private val _starredLoading = MutableStateFlow(false)
    val starredLoading: StateFlow<Boolean> = _starredLoading.asStateFlow()

    private val _starredLoadingMore = MutableStateFlow(false)
    val starredLoadingMore: StateFlow<Boolean> = _starredLoadingMore.asStateFlow()

    private val _starredLoaded = MutableStateFlow(false)
    val starredLoaded: StateFlow<Boolean> = _starredLoaded.asStateFlow()

    private val _starredError = MutableStateFlow<String?>(null)
    val starredError: StateFlow<String?> = _starredError.asStateFlow()

    private val _starredNextPage = MutableStateFlow<Int?>(null)
    val starredNextPage: StateFlow<Int?> = _starredNextPage.asStateFlow()

    // ---------- 下载 ----------
    private val _downloads = MutableStateFlow<Map<String, DownloadState>>(emptyMap())
    val downloads: StateFlow<Map<String, DownloadState>> = _downloads.asStateFlow()

    private val downloadJobs = HashMap<String, Job>()

    init {
        Api.onRateLimit = { info -> _rateLimit.value = info }
        loadSources()
        if (_token.value != null) {
            refreshProfile()
            loadRepos(force = true)
        }
    }

    // ==================== 账号 ====================

    private fun saveToken(value: String?) {
        if (value == null) prefs.edit().remove("token").apply()
        else prefs.edit().putString("token", value).apply()
        _token.value = value
    }

    private fun jsStr(o: JSONObject, key: String): String? {
        if (!o.has(key) || o.isNull(key)) return null
        return o.optString(key, "").ifEmpty { null }
    }

    private fun loadCachedUser(): GitHubUser? {
        val raw = prefs.getString("user_json", null) ?: return null
        return try {
            val o = JSONObject(raw)
            GitHubUser(
                id = o.optLong("id"),
                login = o.optString("login"),
                name = jsStr(o, "name"),
                avatarUrl = jsStr(o, "avatar_url"),
                htmlUrl = jsStr(o, "html_url"),
                bio = jsStr(o, "bio"),
                publicRepos = if (o.has("public_repos") && !o.isNull("public_repos")) o.optInt("public_repos") else null,
                followers = if (o.has("followers") && !o.isNull("followers")) o.optInt("followers") else null,
                following = if (o.has("following") && !o.isNull("following")) o.optInt("following") else null
            )
        } catch (_: Exception) {
            null
        }
    }

    private fun saveUser(u: GitHubUser?) {
        if (u == null) {
            prefs.edit().remove("user_json").apply()
            return
        }
        val o = JSONObject()
            .put("id", u.id)
            .put("login", u.login)
            .put("name", u.name ?: JSONObject.NULL)
            .put("avatar_url", u.avatarUrl ?: JSONObject.NULL)
            .put("html_url", u.htmlUrl ?: JSONObject.NULL)
            .put("bio", u.bio ?: JSONObject.NULL)
            .put("public_repos", u.publicRepos ?: JSONObject.NULL)
            .put("followers", u.followers ?: JSONObject.NULL)
            .put("following", u.following ?: JSONObject.NULL)
        prefs.edit().putString("user_json", o.toString()).apply()
    }

    fun refreshProfile() {
        val t = _token.value ?: return
        viewModelScope.launch {
            try {
                val u = Api.currentUser(t)
                _user.value = u
                saveUser(u)
            } catch (e: ApiException) {
                if (e.statusCode == 401) handleUnauthorized()
            } catch (_: Exception) {
            }
        }
    }

    fun startLogin() {
        if (_loginState.value.loading) return
        loginJob?.cancel()
        _loginState.value = LoginUiState(loading = true)
        loginJob = viewModelScope.launch {
            var cid = effectiveClientId
            val stored = _clientId.value.trim()
            val info: DeviceCodeInfo = try {
                try {
                    Api.requestDeviceCode(cid)
                } catch (e: ApiException) {
                    if (e.statusCode == 404 && stored.isNotEmpty() && stored != Api.DEFAULT_CLIENT_ID) {
                        // 本机保存的自定义 Client ID 失效时自动回退到内置 OAuth App
                        prefs.edit().remove("oauth_client_id").apply()
                        _clientId.value = ""
                        cid = Api.DEFAULT_CLIENT_ID
                        Api.requestDeviceCode(cid)
                    } else {
                        throw e
                    }
                }
            } catch (e: Exception) {
                failLogin(e)
                return@launch
            }

            _loginState.value = LoginUiState(loading = true, info = info)
            var waitSeconds = maxOf(5, info.interval)
            while (isActive) {
                delay(waitSeconds * 1000L)
                when (val result = Api.pollDeviceToken(cid, info.deviceCode)) {
                    is DevicePollResult.Success -> {
                        onLoginSuccess(result.token)
                        return@launch
                    }
                    DevicePollResult.Pending -> Unit
                    DevicePollResult.SlowDown -> waitSeconds += 5
                    is DevicePollResult.Failure -> {
                        _loginState.value = LoginUiState(loading = false, info = null, error = result.message)
                        return@launch
                    }
                }
            }
        }
    }

    private fun failLogin(e: Exception) {
        _loginState.value = LoginUiState(
            loading = false,
            info = null,
            error = "登录启动失败：${e.message ?: "请检查网络"}"
        )
    }

    private fun onLoginSuccess(newToken: String) {
        loginJob = null
        _loginState.value = LoginUiState()
        _repos.value = emptyList()
        _reposLoaded.value = false
        _reposError.value = null
        _reposNextPage.value = null
        saveToken(newToken)
        refreshProfile()
        loadRepos(force = true)
    }

    fun cancelLogin() {
        loginJob?.cancel()
        loginJob = null
        _loginState.value = LoginUiState()
    }

    fun logout() {
        cancelLogin()
        cancelAllDownloads()
        _repos.value = emptyList()
        _reposLoaded.value = false
        _reposError.value = null
        _reposNextPage.value = null
        _reposLoading.value = false
        _reposLoadingMore.value = false
        _exploreResults.value = emptyList()
        _exploreLoaded.value = false
        _exploreError.value = null
        _exploreQuery.value = ""
        _starred.value = emptyList()
        _starredLoaded.value = false
        _starredError.value = null
        _starredNextPage.value = null
        _starredLoading.value = false
        _starredLoadingMore.value = false
        _user.value = null
        saveUser(null)
        saveToken(null)
    }

    private fun handleUnauthorized() {
        logout()
        _reposError.value = "GitHub 登录已失效，请重新登录"
    }

    private fun errText(e: Exception): String = when (e) {
        is ApiException -> e.message ?: "请求失败"
        else -> e.message ?: "请求失败"
    }

    fun saveClientId(value: String) {
        val clean = value.trim()
        if (clean.isEmpty() || clean == Api.DEFAULT_CLIENT_ID) {
            prefs.edit().remove("oauth_client_id").apply()
            _clientId.value = ""
        } else {
            prefs.edit().putString("oauth_client_id", clean).apply()
            _clientId.value = clean
        }
    }

    fun resetClientId() = saveClientId("")

    fun setShowRateLimit(value: Boolean) {
        prefs.edit().putBoolean("show_rate_limit", value).apply()
        _showRateLimit.value = value
    }

    fun setAutoVerify(value: Boolean) {
        prefs.edit().putBoolean("auto_verify", value).apply()
        _autoVerify.value = value
    }

    // ==================== 应用锁 ====================

    private fun hashPin(pin: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
        return digest.digest("packagehub:$pin".toByteArray(Charsets.UTF_8))
            .joinToString("") { String.format("%02x", it) }
    }

    /** 返回 null 表示设置成功，否则返回错误提示。 */
    fun setAppLockPin(pin: String): String? {
        val clean = pin.trim()
        if (!Regex("""\d{4,8}""").matches(clean)) return "请输入 4-8 位数字 PIN"
        prefs.edit()
            .putString("app_lock_pin_hash", hashPin(clean))
            .putBoolean("app_lock_enabled", true)
            .apply()
        _appLockEnabled.value = true
        return null
    }

    fun disableAppLock() {
        prefs.edit()
            .remove("app_lock_pin_hash")
            .putBoolean("app_lock_enabled", false)
            .apply()
        _appLockEnabled.value = false
    }

    fun verifyAppLockPin(pin: String): Boolean {
        val saved = prefs.getString("app_lock_pin_hash", null) ?: return false
        return saved == hashPin(pin.trim())
    }

    // ==================== 配置备份 ====================

    fun exportConfigJson(): String {
        val arr = JSONArray()
        _sources.value.forEach { s ->
            arr.put(
                JSONObject()
                    .put("id", s.id)
                    .put("label", s.label)
                    .put("base_url", s.baseUrl)
            )
        }
        return JSONObject()
            .put("app", "PackageHub Android")
            .put("version", 1)
            .put("exported_at", System.currentTimeMillis())
            .put("sources", arr)
            .put("show_rate_limit", _showRateLimit.value)
            .put("auto_verify", _autoVerify.value)
            .put("oauth_client_id", _clientId.value)
            .toString(2)
    }

    /** 返回 null 表示导入成功，否则返回错误提示。 */
    fun importConfigJson(raw: String): String? {
        return try {
            val o = JSONObject(raw)
            val arr = o.optJSONArray("sources")
            if (arr != null) {
                val list = ArrayList<RepoSource>()
                for (i in 0 until arr.length()) {
                    val item = arr.optJSONObject(i) ?: continue
                    val base = normalizeBaseUrl(item.optString("base_url", item.optString("baseUrl", "")))
                    if (base.isBlank() || !(base.startsWith("http://") || base.startsWith("https://"))) continue
                    val label = item.optString("label").ifBlank { Uri.parse(base).host ?: base }
                    list.add(RepoSource(item.optString("id").ifBlank { UUID.randomUUID().toString() }, label, base))
                }
                _sources.value = list
                saveSources(list)
            }
            if (o.has("show_rate_limit") || o.has("showRateLimit")) {
                setShowRateLimit(o.optBoolean("show_rate_limit", o.optBoolean("showRateLimit", _showRateLimit.value)))
            }
            if (o.has("auto_verify") || o.has("autoVerify")) {
                setAutoVerify(o.optBoolean("auto_verify", o.optBoolean("autoVerify", _autoVerify.value)))
            }
            if (o.has("oauth_client_id")) saveClientId(o.optString("oauth_client_id", ""))
            null
        } catch (e: Exception) {
            "配置解析失败：${e.message ?: "不是有效的备份文件"}"
        }
    }

    // ==================== 项目说明与源码 ====================

    suspend fun fetchRepoReadme(repo: Repo): Result<String?> {
        return try {
            Result.success(Api.readme(_token.value, repo.owner, repo.repoName))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    suspend fun fetchDirectory(repo: Repo, path: String = ""): Result<List<RepoContentItem>> {
        return try {
            Result.success(Api.contents(_token.value, repo.owner, repo.repoName, path, repo.defaultBranch))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    suspend fun fetchFileContent(repo: Repo, path: String): Result<RepoFileContent?> {
        return try {
            Result.success(Api.getFileContent(_token.value, repo.owner, repo.repoName, path, repo.defaultBranch))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    suspend fun saveReadme(repo: Repo, content: String, sha: String?): Result<Unit> {
        val t = _token.value ?: return Result.failure(ApiException(401, "请先登录 GitHub"))
        return try {
            Api.putFile(t, repo.owner, repo.repoName, "README.md", content, "docs: update README.md", sha)
            Result.success(Unit)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    suspend fun saveFile(repo: Repo, path: String, content: String, sha: String?): Result<Unit> {
        val t = _token.value ?: return Result.failure(ApiException(401, "请先登录 GitHub"))
        return try {
            Api.putFile(t, repo.owner, repo.repoName, path, content, "docs: update $path", sha)
            Result.success(Unit)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    suspend fun saveDescription(repo: Repo, description: String?): Result<Repo> {
        val t = _token.value ?: return Result.failure(ApiException(401, "请先登录 GitHub"))
        return try {
            val updated = Api.updateRepo(t, repo.owner, repo.repoName, description)
            Result.success(updated)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    // ==================== 我的项目 ====================

    fun loadRepos(force: Boolean = false) {
        val t = _token.value ?: return
        if (_reposLoading.value) return
        if (!force && _reposLoaded.value) return
        _reposLoading.value = true
        _reposError.value = null
        viewModelScope.launch {
            try {
                val (list, next) = Api.repos(t, 1)
                _repos.value = list
                _reposNextPage.value = next
                _reposLoaded.value = true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e is ApiException && e.statusCode == 401) handleUnauthorized()
                else _reposError.value = errText(e)
            } finally {
                _reposLoading.value = false
            }
        }
    }

    fun loadMoreRepos() {
        val t = _token.value ?: return
        val page = _reposNextPage.value ?: return
        if (_reposLoadingMore.value || _reposLoading.value) return
        _reposLoadingMore.value = true
        viewModelScope.launch {
            try {
                val (list, next) = Api.repos(t, page)
                val merged = LinkedHashMap<Long, Repo>()
                _repos.value.forEach { merged[it.id] = it }
                list.forEach { merged[it.id] = it }
                _repos.value = merged.values.toList()
                _reposNextPage.value = next
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e is ApiException && e.statusCode == 401) handleUnauthorized()
                else _reposError.value = errText(e)
            } finally {
                _reposLoadingMore.value = false
            }
        }
    }

    suspend fun fetchReleases(repo: Repo): Result<List<Release>> {
        return try {
            Result.success(Api.releases(_token.value, repo.owner, repo.repoName))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    suspend fun fetchNetdiskRelease(repo: Repo): Result<Release?> {
        return try {
            Result.success(Api.releaseByTag(_token.value, repo.owner, repo.repoName, "netdisk"))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    // ==================== 软件源 ====================

    private fun loadSources() {
        val raw = prefs.getString("sources_json", null)
        if (raw == null) {
            val defaults = listOf(RepoSource("default", "大飞鱼源", "https://3449919932.github.io"))
            _sources.value = defaults
            saveSources(defaults)
            return
        }
        try {
            val arr = JSONArray(raw)
            val list = ArrayList<RepoSource>(arr.length())
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val base = o.optString("base_url")
                val label = o.optString("label")
                if (base.isNotBlank()) {
                    list.add(
                        RepoSource(
                            id = o.optString("id").ifBlank { UUID.randomUUID().toString() },
                            label = label.ifBlank { base },
                            baseUrl = base
                        )
                    )
                }
            }
            _sources.value = list
        } catch (_: Exception) {
            _sources.value = emptyList()
        }
    }

    private fun saveSources(list: List<RepoSource>) {
        val arr = JSONArray()
        for (s in list) {
            arr.put(
                JSONObject()
                    .put("id", s.id)
                    .put("label", s.label)
                    .put("base_url", s.baseUrl)
            )
        }
        prefs.edit().putString("sources_json", arr.toString()).apply()
    }

    /** 返回 null 表示添加成功，否则返回错误提示。 */
    fun addSource(label: String, url: String): String? {
        val clean = normalizeBaseUrl(url)
        if (clean.isEmpty()) return "请输入源地址"
        val uri = try {
            Uri.parse(clean)
        } catch (_: Exception) {
            return "源地址格式不正确"
        }
        val scheme = uri.scheme?.lowercase()
        if ((scheme != "http" && scheme != "https") || uri.host.isNullOrBlank()) {
            return "请输入合法的 http/https 地址"
        }
        if (_sources.value.any { normalizeBaseUrl(it.baseUrl).equals(clean, ignoreCase = true) }) {
            return "这个源已经添加过了"
        }
        val finalLabel = label.trim().ifBlank { uri.host ?: clean }
        val source = RepoSource(UUID.randomUUID().toString(), finalLabel, clean)
        val updated = _sources.value + source
        _sources.value = updated
        saveSources(updated)
        return null
    }

    fun removeSource(id: String) {
        val updated = _sources.value.filterNot { it.id == id }
        _sources.value = updated
        saveSources(updated)
    }

    suspend fun fetchSourcePackages(source: RepoSource): Result<List<SourcePackage>> {
        return try {
            Result.success(Api.fetchPackages(source.baseUrl))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Result.failure(e)
        }
    }

    // ==================== 发现开源 ====================

    private fun parseDirectRepo(input: String): Pair<String, String>? {
        val s = input.trim()
        if (s.isEmpty() || s.contains(Regex("\\s"))) return null
        val urlMatch = Regex(
            """^(?:https?://)?(?:www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?(?:/.*)?(?:[?#].*)?$""",
            RegexOption.IGNORE_CASE
        ).matchEntire(s)
        if (urlMatch != null) {
            return urlMatch.groupValues[1] to urlMatch.groupValues[2]
        }
        val shortMatch = Regex("""^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$""").matchEntire(s)
        if (shortMatch != null) {
            val owner = shortMatch.groupValues[1]
            val repo = shortMatch.groupValues[2]
            if (owner != "." && owner != ".." && repo != "." && repo != "..") return owner to repo
        }
        return null
    }

    fun searchExplore(query: String) {
        val q = query.trim()
        if (q.isEmpty()) {
            _exploreError.value = "请输入关键词、GitHub 链接或 owner/repo"
            return
        }
        exploreJob?.cancel()
        _exploreQuery.value = q
        _exploreLoading.value = true
        _exploreError.value = null
        _exploreLoaded.value = false
        _exploreResults.value = emptyList()
        _exploreNextPage.value = null

        val direct = parseDirectRepo(q)
        exploreJob = viewModelScope.launch {
            try {
                if (direct != null) {
                    val repo = Api.repoByFullName(_token.value, direct.first, direct.second)
                    _exploreResults.value = listOf(repo)
                    _exploreNextPage.value = null
                } else {
                    val (list, next) = Api.searchRepos(_token.value, q)
                    _exploreResults.value = list
                    _exploreNextPage.value = next
                }
                _exploreLoaded.value = true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e is ApiException && e.statusCode == 401) handleUnauthorized()
                else _exploreError.value = errText(e)
            } finally {
                _exploreLoading.value = false
            }
        }
    }

    fun loadMoreExplore() {
        val page = _exploreNextPage.value ?: return
        val q = _exploreQuery.value
        if (_exploreLoading.value || q.isBlank()) return
        _exploreLoading.value = true
        _exploreError.value = null
        viewModelScope.launch {
            try {
                val (list, next) = Api.searchRepos(_token.value, q, page)
                val merged = LinkedHashMap<Long, Repo>()
                _exploreResults.value.forEach { merged[it.id] = it }
                list.forEach { merged[it.id] = it }
                _exploreResults.value = merged.values.toList()
                _exploreNextPage.value = next
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e is ApiException && e.statusCode == 401) handleUnauthorized()
                else _exploreError.value = errText(e)
            } finally {
                _exploreLoading.value = false
            }
        }
    }

    // ==================== 我的收藏（GitHub Star） ====================

    fun loadStarred(force: Boolean = false) {
        val t = _token.value
        if (t.isNullOrBlank()) {
            _starred.value = emptyList()
            _starredLoaded.value = false
            _starredError.value = "登录后可查看 GitHub Star 收藏"
            return
        }
        if (_starredLoading.value || (_starredLoaded.value && !force)) return
        _starredLoading.value = true
        _starredError.value = null
        viewModelScope.launch {
            try {
                val (list, next) = Api.starredRepos(t, 1)
                _starred.value = list
                _starredNextPage.value = next
                _starredLoaded.value = true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e is ApiException && e.statusCode == 401) handleUnauthorized()
                else _starredError.value = errText(e)
            } finally {
                _starredLoading.value = false
            }
        }
    }

    fun loadMoreStarred() {
        val t = _token.value ?: return
        val page = _starredNextPage.value ?: return
        if (_starredLoading.value || _starredLoadingMore.value) return
        _starredLoadingMore.value = true
        _starredError.value = null
        viewModelScope.launch {
            try {
                val (list, next) = Api.starredRepos(t, page)
                val merged = LinkedHashMap<Long, Repo>()
                _starred.value.forEach { merged[it.id] = it }
                list.forEach { merged[it.id] = it }
                _starred.value = merged.values.toList()
                _starredNextPage.value = next
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e is ApiException && e.statusCode == 401) handleUnauthorized()
                else _starredError.value = errText(e)
            } finally {
                _starredLoadingMore.value = false
            }
        }
    }

    suspend fun fetchRepoStarred(owner: String, repo: String): Result<Boolean> {
        return try {
            Result.success(Api.isRepoStarred(_token.value, owner, repo))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    suspend fun setRepoStarred(repo: Repo, starred: Boolean): Result<Unit> {
        val t = _token.value ?: return Result.failure(ApiException(401, "请先登录 GitHub"))
        return try {
            Api.setRepoStarred(t, repo.owner, repo.repoName, starred)
            if (_starredLoaded.value || _starred.value.isNotEmpty()) {
                _starred.update { list ->
                    if (starred) listOf(repo) + list.filter { it.id != repo.id }
                    else list.filter { it.id != repo.id }
                }
            }
            if (!starred) _starredError.value = null
            Result.success(Unit)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    suspend fun fetchPublicDetail(target: PublicTarget): Result<PublicDetail> {
        val t = _token.value
        return try {
            val repo = target.repo ?: Api.repoByFullName(t, target.owner, target.name)
            val releases = try {
                Api.releases(t, repo.owner, repo.repoName).filter { !it.draft }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                emptyList()
            }
            val readme = try {
                Api.readme(t, repo.owner, repo.repoName)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                null
            }
            val contents = try {
                Api.contents(t, repo.owner, repo.repoName, ref = repo.defaultBranch)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                emptyList()
            }
            Result.success(PublicDetail(repo = repo, releases = releases, readme = readme, contents = contents))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is ApiException && e.statusCode == 401) handleUnauthorized()
            Result.failure(e)
        }
    }

    // ==================== 下载 ====================

    fun assetKey(asset: ReleaseAsset): String = "asset:${asset.id}"

    fun sourcePackageKey(source: RepoSource, pkg: SourcePackage): String = "source:${source.id}:${pkg.id}"

    private fun setDownload(key: String, state: DownloadState) {
        _downloads.update { map -> map + (key to state) }
    }

    fun downloadAsset(repo: Repo, asset: ReleaseAsset) {
        val key = assetKey(asset)
        if (_downloads.value[key]?.status == DownloadStatus.RUNNING) return
        if (asset.id <= 0) {
            setDownload(
                key,
                DownloadState(key = key, fileName = asset.displayName, status = DownloadStatus.FAILED, message = "缺少资产 ID")
            )
            return
        }
        val ctx = getApplication<Application>()
        val dest = File(File(downloadsRoot(ctx), "releases"), safeFileName(asset.displayName))
        dest.parentFile?.mkdirs()
        val url = "${Api.API_BASE}/repos/${repo.owner}/${repo.repoName}/releases/assets/${asset.id}"
        val headers = Api.releaseAssetDownloadHeaders(_token.value)
        startDownload(
            key = key,
            fileName = asset.displayName,
            url = url,
            headers = headers,
            dest = dest,
            expectedSha256 = asset.expectedSha256,
            mime = mimeForFile(asset.displayName)
        )
    }

    fun repoZipKey(repo: Repo): String = "repozip:${repo.fullName}"

    fun downloadRepoZip(repo: Repo) {
        val t = _token.value
        if (t.isNullOrBlank()) {
            setDownload(
                repoZipKey(repo),
                DownloadState(key = repoZipKey(repo), fileName = "源码.zip", status = DownloadStatus.FAILED, message = "请先登录 GitHub")
            )
            return
        }
        val key = repoZipKey(repo)
        if (_downloads.value[key]?.status == DownloadStatus.RUNNING) return
        val ctx = getApplication<Application>()
        val branch = repo.defaultBranch?.takeIf { it.isNotBlank() } ?: "main"
        val fileName = "${safeFileName(repo.repoName)}-${safeFileName(branch)}.zip"
        val dest = File(File(downloadsRoot(ctx), "repos"), fileName)
        dest.parentFile?.mkdirs()
        val url = "${Api.API_BASE}/repos/${repo.owner}/${repo.repoName}/zipball/${android.net.Uri.encode(branch)}"
        val headers = Api.releaseAssetDownloadHeaders(t)
        startDownload(
            key = key,
            fileName = fileName,
            url = url,
            headers = headers,
            dest = dest,
            expectedSha256 = null,
            mime = "application/zip"
        )
    }

    fun downloadSourcePackage(source: RepoSource, pkg: SourcePackage) {
        val key = sourcePackageKey(source, pkg)
        if (_downloads.value[key]?.status == DownloadStatus.RUNNING) return
        if (pkg.filename.isBlank()) {
            setDownload(
                key,
                DownloadState(key = key, fileName = pkg.name, status = DownloadStatus.FAILED, message = "源索引里缺少 Filename")
            )
            return
        }
        val ctx = getApplication<Application>()
        val dir = File(downloadsRoot(ctx), "sources/${source.id.take(8)}")
        val name = safeFileName(pkg.filename)
        val dest = File(dir, name)
        dest.parentFile?.mkdirs()
        val url = normalizeBaseUrl(source.baseUrl) + "/" + pkg.filename.trimStart('/')
        startDownload(
            key = key,
            fileName = name,
            url = url,
            headers = mapOf("User-Agent" to "PackageHub-Android"),
            dest = dest,
            expectedSha256 = pkg.sha256,
            mime = mimeForFile(name)
        )
    }

    private fun startDownload(
        key: String,
        fileName: String,
        url: String,
        headers: Map<String, String>,
        dest: File,
        expectedSha256: String?,
        mime: String
    ) {
        downloadJobs.remove(key)?.cancel()
        setDownload(
            key,
            DownloadState(key = key, fileName = fileName, status = DownloadStatus.RUNNING, progress = 0f)
        )
        val verify = _autoVerify.value && !expectedSha256.isNullOrBlank()
        val job = viewModelScope.launch {
            try {
                val result = Api.downloadToFile(
                    url = url,
                    headers = headers,
                    dest = dest,
                    expectedSha256 = expectedSha256,
                    verify = verify
                ) { read, total ->
                    val existing = _downloads.value[key]
                    if (existing != null) {
                        val progress = if (total > 0) (read.toFloat() / total.toFloat()).coerceIn(0f, 1f) else 0f
                        setDownload(
                            key,
                            existing.copy(
                                status = DownloadStatus.RUNNING,
                                progress = progress,
                                bytesRead = read,
                                totalBytes = total
                            )
                        )
                    }
                }
                setDownload(
                    key,
                    DownloadState(
                        key = key,
                        fileName = fileName,
                        status = DownloadStatus.DONE,
                        progress = 1f,
                        bytesRead = result.bytes,
                        totalBytes = result.bytes,
                        path = dest.absolutePath,
                        mime = mime
                    )
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val msg = when (e) {
                    is ApiException -> e.message ?: "下载失败"
                    else -> e.message ?: "下载失败"
                }
                setDownload(
                    key,
                    DownloadState(key = key, fileName = fileName, status = DownloadStatus.FAILED, message = msg)
                )
            } finally {
                downloadJobs.remove(key)
            }
        }
        downloadJobs[key] = job
    }

    fun retryAsset(repo: Repo, asset: ReleaseAsset) = downloadAsset(repo, asset)

    fun retrySourcePackage(source: RepoSource, pkg: SourcePackage) = downloadSourcePackage(source, pkg)

    private fun cancelAllDownloads() {
        downloadJobs.values.forEach { it.cancel() }
        downloadJobs.clear()
        _downloads.value = emptyMap()
    }

    override fun onCleared() {
        super.onCleared()
        downloadJobs.values.forEach { it.cancel() }
    }
}