package com.packagehub.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.packagehub.app.AppViewModel
import com.packagehub.app.AssetKind
import com.packagehub.app.DownloadState
import com.packagehub.app.Release
import com.packagehub.app.ReleaseAsset
import com.packagehub.app.Repo
import com.packagehub.app.ReadmeTranslationService
import com.packagehub.app.formatBytes
import com.packagehub.app.formatDateOnly
import com.packagehub.app.openUrl
import com.packagehub.app.shareFile
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ProjectDetailScreen(
    vm: AppViewModel,
    repo: Repo,
    onBack: () -> Unit
) {
    val context = LocalContext.current
    val downloads by vm.downloads.collectAsState()
    var releases by remember { mutableStateOf<List<Release>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var selectedRelease by remember { mutableStateOf<Release?>(null) }
    var reloadKey by remember { mutableIntStateOf(0) }
    val install = rememberApkInstaller()
    var showReadme by remember { mutableStateOf(false) }
    var showSourceBrowser by remember { mutableStateOf(false) }
    val selected = selectedRelease

    if (selected != null) {
        ReleaseDetailScreen(
            vm = vm,
            repo = repo,
            release = selected,
            onBack = { selectedRelease = null }
        )
        return
    }
    BackHandler { onBack() }

    if (showSourceBrowser) {
        SourceBrowserScreen(vm = vm, repo = repo, onBack = { showSourceBrowser = false })
        return
    }
    if (showReadme) {
        ReadmeViewerScreen(
            vm = vm,
            repo = repo,
            description = repo.description,
            onBack = { showReadme = false }
        )
        return
    }

    LaunchedEffect(repo.fullName, reloadKey) {
        loading = true
        error = null
        vm.fetchReleases(repo)
            .onSuccess { list -> releases = list.filter { !it.draft } }
            .onFailure { e -> error = e.message ?: "加载 Release 失败" }
        loading = false
    }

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
                            text = repo.name,
                            fontWeight = FontWeight.Bold,
                            fontSize = 18.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            text = repo.fullName,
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
            item {
                RepoHeaderCard(
                    repo = repo,
                    onOpenReadme = { showReadme = true },
                    onOpenSource = { showSourceBrowser = true }
                )
            }

            item {
                val zipKey = vm.repoZipKey(repo)
                val zipDl: DownloadState? = downloads[zipKey]
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(14.dp)) {
                        Text("下载项目源码 ZIP", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        Spacer(Modifier.height(4.dp))
                        Text(
                            "下载当前默认分支的完整源码压缩包；Android 端项目页只提供查看与下载，不提供上传、删除或编辑。",
                            fontSize = 12.sp,
                            lineHeight = 18.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        Spacer(Modifier.height(10.dp))
                        DownloadControl(
                            state = zipDl,
                            isApk = false,
                            onDownload = { vm.downloadRepoZip(repo) },
                            onRetry = { vm.downloadRepoZip(repo) },
                            onInstall = {},
                            onShare = { path -> shareFile(context, path, zipDl?.fileName ?: "source.zip") }
                        )
                    }
                }
            }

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

            when {
                loading && releases.isEmpty() -> {
                    item {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 50.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            CircularProgressIndicator()
                        }
                    }
                }
                releases.isEmpty() && !loading -> {
                    item {
                        ElevatedCard(
                            shape = RoundedCornerShape(16.dp),
                            colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface)
                        ) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(16.dp),
                                horizontalAlignment = Alignment.CenterHorizontally
                            ) {
                                Text("还没有 Release", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                                Spacer(Modifier.height(6.dp))
                                Text(
                                    text = "在 GitHub 仓库里发布 Release 并上传 APK 等附件后，回到这里刷新即可直接下载安装。",
                                    fontSize = 13.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                                if (!repo.htmlUrl.isNullOrBlank()) {
                                    Spacer(Modifier.height(12.dp))
                                    OutlinedButton(onClick = { openUrl(context, repo.htmlUrl) }) {
                                        Text("在 GitHub 上打开")
                                    }
                                }
                            }
                        }
                    }
                }
                else -> {
                    items(releases, key = { it.id }) { release ->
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
fun RepoHeaderCard(
    repo: Repo,
    onOpenReadme: (() -> Unit)? = null,
    onOpenSource: (() -> Unit)? = null
) {
    val context = LocalContext.current
    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = repo.fullName,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 15.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.size(6.dp))
                if (repo.isPrivate) PillBadge("私有", Color(0xFFD97706))
                else PillBadge("公开", Color(0xFF16A34A))
            }
            if (!repo.description.isNullOrBlank()) {
                Spacer(Modifier.height(8.dp))
                Text(
                    text = repo.description,
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Spacer(Modifier.height(10.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                if (!repo.language.isNullOrBlank()) {
                    Text(
                        text = repo.language,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.primary,
                        fontWeight = FontWeight.Medium
                    )
                }
                if (!repo.updatedAt.isBlank()) {
                    Text(
                        text = "更新于 ${formatDateOnly(repo.updatedAt)}",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                if (repo.stargazersCount != null) {
                    Text(
                        text = "★ ${repo.stargazersCount}",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
            if (onOpenReadme != null || onOpenSource != null) {
                Spacer(Modifier.height(12.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    if (onOpenReadme != null) {
                        OutlinedButton(
                            onClick = onOpenReadme,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
                        ) { Text("查看说明", fontSize = 12.sp) }
                    }
                    if (onOpenSource != null) {
                        OutlinedButton(
                            onClick = onOpenSource,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
                        ) { Text("浏览源码", fontSize = 12.sp) }
                    }
                }
            }
            if (!repo.htmlUrl.isNullOrBlank()) {
                Spacer(Modifier.height(8.dp))
                OutlinedButton(onClick = { openUrl(context, repo.htmlUrl) }) {
                    Text("在 GitHub 上打开")
                }
            }
        }
    }
}

@Composable
fun ReleaseCard(
    repo: Repo,
    release: Release,
    downloads: Map<String, DownloadState>,
    vm: AppViewModel,
    onInstall: (String) -> Unit,
    onShare: (String, String) -> Unit
) {
    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = release.tagName,
                    fontWeight = FontWeight.Bold,
                    fontSize = 16.sp,
                    modifier = Modifier.weight(1f)
                )
                if (release.prerelease) PillBadge("预发布", Color(0xFFD97706))
            }
            if (!release.name.isNullOrBlank()) {
                Spacer(Modifier.height(3.dp))
                Text(
                    text = release.name,
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Spacer(Modifier.height(3.dp))
            Text(
                text = "发布于 ${formatDateOnly(release.publishedAt ?: release.createdAt)}",
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(10.dp))
            if (release.assets.isEmpty()) {
                Text(
                    text = "这个 Release 没有附件",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                release.assets.forEachIndexed { index, asset ->
                    if (index > 0) {
                        Spacer(Modifier.height(10.dp))
                        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
                        Spacer(Modifier.height(10.dp))
                    }
                    ReleaseAssetItem(
                        repo = repo,
                        asset = asset,
                        state = downloads[vm.assetKey(asset)],
                        vm = vm,
                        onInstall = onInstall,
                        onShare = onShare
                    )
                }
            }
        }
    }
}

private fun kindLabel(kind: AssetKind): String = when (kind) {
    AssetKind.APK -> "APK"
    AssetKind.DEB -> "DEB"
    AssetKind.IPA -> "IPA"
    AssetKind.OTHER -> "文件"
}

private fun kindColor(kind: AssetKind): Color = when (kind) {
    AssetKind.APK -> Color(0xFF2563EB)
    AssetKind.DEB -> Color(0xFF7C3AED)
    AssetKind.IPA -> Color(0xFF0D9488)
    AssetKind.OTHER -> Color(0xFF64748B)
}

@Composable
private fun ReleaseAssetItem(
    repo: Repo,
    asset: ReleaseAsset,
    state: DownloadState?,
    vm: AppViewModel,
    onInstall: (String) -> Unit,
    onShare: (String, String) -> Unit
) {
    val color = kindColor(asset.kind)
    Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Surface(
                shape = RoundedCornerShape(10.dp),
                color = color.copy(alpha = 0.12f),
                modifier = Modifier.size(40.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Text(
                        text = kindLabel(asset.kind),
                        color = color,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold
                    )
                }
            }
            Spacer(Modifier.size(10.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = asset.displayName,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                Spacer(Modifier.height(2.dp))
                val meta = buildString {
                    append(formatBytes(asset.size))
                    if (asset.downloadCount != null) append(" · ${asset.downloadCount} 次下载")
                }
                Text(
                    text = meta,
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
        Spacer(Modifier.height(8.dp))
        DownloadControl(
            state = state,
            isApk = asset.kind == AssetKind.APK,
            onDownload = { vm.downloadAsset(repo, asset) },
            onRetry = { vm.retryAsset(repo, asset) },
            onInstall = onInstall,
            onShare = { path -> onShare(path, asset.displayName) }
        )
    }
}
@Composable
fun ReleaseVersionRow(
    release: Release,
    onClick: () -> Unit
) {
    val totalSize = release.assets.sumOf { it.size }
    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier.fillMaxWidth().clickable { onClick() }
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 13.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = release.tagName,
                        fontWeight = FontWeight.Bold,
                        fontSize = 16.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false)
                    )
                    if (release.prerelease) {
                        Spacer(Modifier.size(6.dp))
                        PillBadge("预发布", Color(0xFFD97706))
                    }
                }
                if (!release.name.isNullOrBlank() && release.name != release.tagName) {
                    Spacer(Modifier.height(2.dp))
                    Text(
                        text = release.name,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Spacer(Modifier.height(4.dp))
                Text(
                    text = buildString {
                        append("发布于 ${formatDateOnly(release.publishedAt ?: release.createdAt)}")
                        append(" · ${release.assets.size} 个附件")
                        if (totalSize > 0) append(" · ${formatBytes(totalSize)}")
                    },
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Spacer(Modifier.size(8.dp))
            Text(
                text = "›",
                fontSize = 24.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReleaseDetailScreen(
    vm: AppViewModel,
    repo: Repo,
    release: Release,
    onBack: () -> Unit
) {
    BackHandler { onBack() }
    val context = LocalContext.current
    val downloads by vm.downloads.collectAsState()
    val token by vm.token.collectAsState()
    val install = rememberApkInstaller()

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
                            text = release.tagName.ifBlank { "Release" },
                            fontWeight = FontWeight.Bold,
                            fontSize = 17.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            text = repo.fullName,
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background)
            )
        }
    ) { padding ->
        LazyColumn(
            modifier = Modifier.padding(padding),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            item {
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(14.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                text = release.tagName.ifBlank { "Release" },
                                fontWeight = FontWeight.Bold,
                                fontSize = 17.sp,
                                modifier = Modifier.weight(1f)
                            )
                            if (release.prerelease) PillBadge("预发布", Color(0xFFD97706))
                        }
                        if (!release.name.isNullOrBlank() && release.name != release.tagName) {
                            Spacer(Modifier.height(3.dp))
                            Text(
                                text = release.name,
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = "发布于 ${formatDateOnly(release.publishedAt ?: release.createdAt)} · ${release.assets.size} 个附件",
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        if (!release.body.isNullOrBlank()) {
                            Spacer(Modifier.height(12.dp))
                            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.25f))
                            Spacer(Modifier.height(10.dp))
                            MarkdownReadmeView(
                                text = release.body.orEmpty(),
                                owner = repo.owner,
                                repoName = repo.repoName,
                                token = token
                            )
                        }
                    }
                }
            }

            item {
                Text(
                    text = "附件（${release.assets.size}）",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 14.sp,
                    modifier = Modifier.padding(start = 2.dp, top = 2.dp)
                )
            }

            if (release.assets.isEmpty()) {
                item {
                    ElevatedCard(
                        shape = RoundedCornerShape(16.dp),
                        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text(
                            text = "这个 Release 没有附件",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(14.dp)
                        )
                    }
                }
            } else {
                items(release.assets, key = { it.id }) { asset ->
                    ElevatedCard(
                        shape = RoundedCornerShape(16.dp),
                        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(modifier = Modifier.padding(14.dp)) {
                            ReleaseAssetItem(
                                repo = repo,
                                asset = asset,
                                state = downloads[vm.assetKey(asset)],
                                vm = vm,
                                onInstall = install,
                                onShare = { path, name -> shareFile(context, path, name) }
                            )
                        }
                    }
                }
            }
        }
    }
}
