package com.packagehub.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Button
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.packagehub.app.AppViewModel
import com.packagehub.app.Repo
import com.packagehub.app.PublicDetail
import com.packagehub.app.PublicTarget
import com.packagehub.app.RepoContentItem
import com.packagehub.app.Release
import com.packagehub.app.ReadmeTranslationService
import com.packagehub.app.formatBytes
import com.packagehub.app.shareFile
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ExploreScreen(
    vm: AppViewModel,
    onOpenPublic: (PublicTarget) -> Unit,
    onOpenStarred: () -> Unit
) {
    val results by vm.exploreResults.collectAsState()
    val loading by vm.exploreLoading.collectAsState()
    val error by vm.exploreError.collectAsState()
    val loaded by vm.exploreLoaded.collectAsState()
    val nextPage by vm.exploreNextPage.collectAsState()

    var input by rememberSaveable { mutableStateOf(vm.exploreQuery.value) }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                title = { Text("发现开源", fontWeight = FontWeight.Bold) },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                ),
                actions = {
                    IconButton(onClick = onOpenStarred) {
                        Text(
                            text = "★",
                            fontSize = 19.sp,
                            color = MaterialTheme.colorScheme.primary
                        )
                    }
                }
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
        ) {
            OutlinedTextField(
                value = input,
                onValueChange = { input = it },
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp),
                placeholder = { Text("搜索关键词、粘贴 GitHub 链接或 owner/repo") },
                leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                trailingIcon = {
                    if (input.isNotEmpty()) {
                        IconButton(onClick = { input = "" }) {
                            Icon(Icons.Default.Clear, contentDescription = "清除")
                        }
                    }
                },
                singleLine = true,
                shape = RoundedCornerShape(14.dp),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { vm.searchExplore(input) })
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "例如：Android、TrollStore，或直接粘贴 https://github.com/owner/repo",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f)
                )
                TextButton(
                    onClick = { vm.searchExplore(input) },
                    enabled = !loading
                ) {
                    Text("搜索")
                }
            }

            if (!error.isNullOrBlank()) {
                Surface(
                    color = MaterialTheme.colorScheme.error.copy(alpha = 0.08f),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 4.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.padding(start = 12.dp, end = 4.dp, top = 4.dp, bottom = 4.dp)
                    ) {
                        Text(
                            text = error.orEmpty(),
                            color = MaterialTheme.colorScheme.error,
                            fontSize = 12.sp,
                            modifier = Modifier.weight(1f)
                        )
                        TextButton(onClick = { vm.searchExplore(input) }) {
                            Text("重试")
                        }
                    }
                }
            }

            when {
                loading && results.isEmpty() -> {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f),
                        contentAlignment = Alignment.Center
                    ) {
                        CircularProgressIndicator()
                    }
                }
                !loaded -> {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .padding(28.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Surface(
                                shape = RoundedCornerShape(24.dp),
                                color = MaterialTheme.colorScheme.primaryContainer,
                                modifier = Modifier.size(80.dp)
                            ) {
                                Box(contentAlignment = Alignment.Center) {
                                    Text("🌐", fontSize = 34.sp)
                                }
                            }
                            Spacer(Modifier.height(16.dp))
                            Text("搜索 GitHub 开源项目", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                            Spacer(Modifier.height(6.dp))
                            Text(
                                text = "输入关键词搜索公开仓库，或粘贴 GitHub 链接 / owner/repo 直接打开，查看 README、顶层文件和 Release 附件。",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                textAlign = TextAlign.Center
                            )
                        }
                    }
                }
                else -> {
                    LazyColumn(
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f),
                        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 24.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        item {
                            Text(
                                text = "找到 ${results.size} 个项目",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        if (results.isEmpty()) {
                            item {
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(vertical = 40.dp),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                        Text("没有找到匹配的项目", fontWeight = FontWeight.Medium)
                                        Spacer(Modifier.height(4.dp))
                                        Text(
                                            "换个关键词，或直接粘贴 GitHub 仓库链接",
                                            fontSize = 12.sp,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                }
                            }
                        } else {
                            items(results, key = { it.id }) { repo ->
                                RepoCard(
                                    repo = repo,
                                    showOwner = true,
                                    onClick = {
                                        onOpenPublic(PublicTarget(repo.owner, repo.repoName, repo))
                                    }
                                )
                            }
                            if (nextPage != null) {
                                item {
                                    Box(
                                        modifier = Modifier.fillMaxWidth(),
                                        contentAlignment = Alignment.Center
                                    ) {
                                        if (loading) {
                                            CircularProgressIndicator(modifier = Modifier.size(24.dp))
                                        } else {
                                            TextButton(onClick = { vm.loadMoreExplore() }) {
                                                Text("加载更多（已加载 ${results.size} 个）")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PublicRepoDetailScreen(
    vm: AppViewModel,
    target: PublicTarget,
    onBack: () -> Unit
) {
    val context = LocalContext.current
    val downloads by vm.downloads.collectAsState()
    val token by vm.token.collectAsState()
    var detail by remember { mutableStateOf<PublicDetail?>(null) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var reloadKey by remember { mutableIntStateOf(0) }
    var selectedRelease by remember { mutableStateOf<Release?>(null) }
    val install = rememberApkInstaller()

    LaunchedEffect(target.owner, target.name, reloadKey) {
        loading = true
        error = null
        vm.fetchPublicDetail(target)
            .onSuccess { detail = it }
            .onFailure { e -> error = e.message ?: "加载失败" }
        loading = false
    }

    val selected = selectedRelease
    val loadedDetail = detail
    if (selected != null && loadedDetail != null) {
        ReleaseDetailScreen(
            vm = vm,
            repo = loadedDetail.repo,
            release = selected,
            onBack = { selectedRelease = null }
        )
        return
    }
    BackHandler { onBack() }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                title = {
                    Column {
                        Text(
                            text = detail?.repo?.name ?: target.name,
                            fontWeight = FontWeight.Bold,
                            fontSize = 17.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        val fullName = detail?.repo?.fullName ?: "${target.owner}/${target.name}"
                        Text(
                            text = fullName,
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                ),
                actions = {
                    IconButton(
                        onClick = { reloadKey += 1 },
                        enabled = !loading
                    ) {
                        Icon(Icons.Default.Refresh, contentDescription = "刷新")
                    }
                }
            )
        }
    ) { padding ->
        LazyColumn(
            modifier = Modifier.padding(padding),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (!error.isNullOrBlank()) {
                item {
                    Surface(
                        color = MaterialTheme.colorScheme.error.copy(alpha = 0.08f),
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.padding(start = 12.dp, end = 4.dp, top = 4.dp, bottom = 4.dp)
                        ) {
                            Text(
                                text = error.orEmpty(),
                                color = MaterialTheme.colorScheme.error,
                                fontSize = 12.sp,
                                modifier = Modifier.weight(1f)
                            )
                            TextButton(onClick = { reloadKey += 1 }) {
                                Text("重试")
                            }
                        }
                    }
                }
            }

            if (loading && detail == null) {
                item {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 60.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        CircularProgressIndicator()
                    }
                }
            }

            val d = detail
            if (d != null) {
                item { RepoHeaderCard(d.repo) }
                item { RepoStarCard(vm = vm, repo = d.repo) }

                if (d.contents.isNotEmpty()) {
                    item { RepoContentsCard(d.contents) }
                }

                if (!d.readme.isNullOrBlank()) {
                    item {
                        Column {
                            Text(
                                text = "README 说明",
                                fontWeight = FontWeight.SemiBold,
                                fontSize = 14.sp,
                                modifier = Modifier.padding(start = 2.dp, bottom = 6.dp)
                            )
                            PublicReadmeCard(vm = vm, repo = d.repo, raw = d.readme.orEmpty())
                        }
                    }
                }

                item {
                    Text(
                        text = "Release（${d.releases.size}）",
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 14.sp,
                        modifier = Modifier.padding(start = 2.dp, top = 2.dp)
                    )
                }

                if (d.releases.isEmpty()) {
                    item {
                        ElevatedCard(
                            shape = RoundedCornerShape(16.dp),
                            colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(
                                text = "这个仓库还没有发布 Release",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(14.dp)
                            )
                        }
                    }
                } else {
                    items(d.releases, key = { it.id }) { release ->
                        ReleaseVersionRow(release = release) {
                            selectedRelease = release
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PublicReadmeCard(vm: AppViewModel, repo: Repo, raw: String) {
    val token by vm.token.collectAsState()
    val scope = rememberCoroutineScope()
    var translated by remember(raw) { mutableStateOf<String?>(null) }
    var showTranslated by remember(raw) { mutableStateOf(false) }
    var translating by remember(raw) { mutableStateOf(false) }
    var translateError by remember(raw) { mutableStateOf<String?>(null) }

    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = if (showTranslated && translated != null) "README.md · 中文译文" else "README.md",
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.weight(1f)
                )
                TextButton(
                    enabled = !translating,
                    onClick = {
                        if (translated != null) {
                            showTranslated = !showTranslated
                            translateError = null
                        } else if (raw.isNotBlank()) {
                            translating = true
                            translateError = null
                            scope.launch {
                                try {
                                    translated = ReadmeTranslationService.translateToSimplifiedChinese(raw)
                                    showTranslated = true
                                } catch (e: Exception) {
                                    translateError = e.message ?: "翻译失败，请稍后再试"
                                } finally {
                                    translating = false
                                }
                            }
                        }
                    },
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp)
                ) {
                    if (translating) {
                        CircularProgressIndicator(modifier = Modifier.size(13.dp), strokeWidth = 2.dp)
                        Spacer(Modifier.size(4.dp))
                        Text("翻译中…", fontSize = 12.sp)
                    } else {
                        Text(
                            when {
                                translated == null -> "翻译为中文"
                                showTranslated -> "查看原文"
                                else -> "查看译文"
                            },
                            fontSize = 12.sp
                        )
                    }
                }
            }
            if (!translateError.isNullOrBlank()) {
                Text(
                    text = "翻译失败：${translateError.orEmpty()}",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(bottom = 4.dp)
                )
            }
            Spacer(Modifier.height(4.dp))
            MarkdownReadmeView(
                text = if (showTranslated && translated != null) translated.orEmpty() else raw,
                owner = repo.owner,
                repoName = repo.repoName,
                token = token
            )
        }
    }
}

@Composable
private fun RepoStarCard(vm: AppViewModel, repo: Repo) {
    var starred by remember(repo.id) { mutableStateOf<Boolean?>(null) }
    var working by remember(repo.id) { mutableStateOf(false) }
    var error by remember(repo.id) { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    LaunchedEffect(repo.id) {
        starred = null
        error = null
        vm.fetchRepoStarred(repo.owner, repo.repoName)
            .onSuccess { starred = it }
            .onFailure { error = it.message ?: "查询 Star 状态失败" }
    }

    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "我的收藏",
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 14.sp
                    )
                    Spacer(Modifier.height(2.dp))
                    Text(
                        text = when {
                            error != null -> "登录后可 Star 到 GitHub 账号并收藏"
                            starred == true -> "已 Star 到你的 GitHub 账号，同步显示在「我的收藏」"
                            starred == false -> "Star 会同步到 GitHub 账号，相当于云端收藏"
                            else -> "正在查询 GitHub Star 状态…"
                        },
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Spacer(Modifier.size(10.dp))
                if (starred == null && error == null) {
                    CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                } else {
                    Button(
                        onClick = {
                            val current = starred ?: return@Button
                            if (working) return@Button
                            working = true
                            error = null
                            val target = !current
                            scope.launch {
                                vm.setRepoStarred(repo, target)
                                    .onSuccess { starred = target }
                                    .onFailure { error = it.message ?: "Star 操作失败" }
                                working = false
                            }
                        },
                        enabled = starred != null && !working
                    ) {
                        if (working) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = MaterialTheme.colorScheme.onPrimary
                            )
                        } else {
                            Text(
                                text = if (starred == true) "已 Star · 点按取消" else "★ Star 收藏",
                                fontSize = 12.sp
                            )
                        }
                    }
                }
            }
            if (error != null && starred == null) {
                Spacer(Modifier.height(4.dp))
                Text(
                    text = error.orEmpty(),
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.error
                )
            }
        }
    }
}

@Composable
private fun RepoContentsCard(contents: List<RepoContentItem>) {
    val sorted = remember(contents) {
        contents.sortedWith(
            compareBy<RepoContentItem> { if (it.type == "dir") 0 else 1 }
                .thenBy { it.name.lowercase() }
        )
    }
    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = "仓库文件",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 14.sp,
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = "顶层 · ${contents.size} 项",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Spacer(Modifier.height(6.dp))
            sorted.take(50).forEachIndexed { index, item ->
                if (index > 0) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.25f))
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 6.dp)
                ) {
                    Text(if (item.type == "dir") "📁" else "📄", fontSize = 14.sp)
                    Spacer(Modifier.size(8.dp))
                    Text(
                        text = item.name,
                        fontSize = 13.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    if (item.type != "dir") {
                        Text(
                            text = formatBytes(item.size),
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            }
            if (sorted.size > 50) {
                Spacer(Modifier.height(4.dp))
                Text(
                    text = "仅显示前 50 项，完整源码请在 GitHub 查看",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}