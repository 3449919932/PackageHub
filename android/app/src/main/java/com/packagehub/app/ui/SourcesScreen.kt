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
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Delete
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
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.packagehub.app.AppViewModel
import coil.compose.AsyncImage
import com.packagehub.app.AssetKind
import com.packagehub.app.DownloadState
import com.packagehub.app.RepoSource
import com.packagehub.app.SourcePackage
import com.packagehub.app.assetKind
import com.packagehub.app.normalizeBaseUrl
import com.packagehub.app.shareFile

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SourcesScreen(
    vm: AppViewModel,
    onOpenSource: (RepoSource) -> Unit
) {
    val sources by vm.sources.collectAsState()
    var showAdd by remember { mutableStateOf(false) }
    var pendingDelete by remember { mutableStateOf<RepoSource?>(null) }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                title = { Text("软件源", fontWeight = FontWeight.Bold) },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                ),
                actions = {
                    IconButton(onClick = { showAdd = true }) {
                        Icon(Icons.Default.Add, contentDescription = "添加软件源")
                    }
                }
            )
        }
    ) { padding ->
        LazyColumn(
            modifier = Modifier.padding(padding),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            item {
                Surface(
                    color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.55f),
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(14.dp)) {
                        Text("越狱源 / 第三方软件源", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = "这里是 Sileo / Cydia 等越狱源常用的 Packages 索引入口（包文件通常是 .deb），不是手机应用商店；只要提供 Packages 或 Packages.gz 的第三方源也都可以添加。\n点右上角 + 填源地址，例如 https://用户名.github.io 。",
                            fontSize = 12.sp,
                            lineHeight = 17.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            }

            if (sources.isEmpty()) {
                item {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 36.dp),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Text("还没有软件源", fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.height(4.dp))
                        Text(
                            "添加一个源地址后，就能在这里浏览包列表并下载",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center
                        )
                        Spacer(Modifier.height(12.dp))
                        Button(onClick = { showAdd = true }) {
                            Text("添加软件源")
                        }
                    }
                }
            } else {
                items(sources, key = { it.id }) { source ->
                    SourceCard(
                        source = source,
                        onClick = { onOpenSource(source) },
                        onDelete = { pendingDelete = source }
                    )
                }
            }
        }
    }

    if (showAdd) {
        AddSourceDialog(vm = vm, onDismiss = { showAdd = false })
    }

    val toDelete = pendingDelete
    if (toDelete != null) {
        AlertDialog(
            onDismissRequest = { pendingDelete = null },
            title = { Text("删除软件源？") },
            text = { Text("会从列表移除「${toDelete.label}」（${toDelete.baseUrl}），不会影响 GitHub 上的源仓库。") },
            confirmButton = {
                TextButton(onClick = {
                    vm.removeSource(toDelete.id)
                    pendingDelete = null
                }) {
                    Text("删除", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingDelete = null }) {
                    Text("取消")
                }
            }
        )
    }
}

@Composable
private fun SourceCard(
    source: RepoSource,
    onClick: () -> Unit,
    onDelete: () -> Unit
) {
    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.padding(start = 14.dp, end = 4.dp, top = 12.dp, bottom = 12.dp)
        ) {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.primaryContainer,
                modifier = Modifier.size(42.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Text("📚", fontSize = 20.sp)
                    val iconUrl = normalizeBaseUrl(source.baseUrl) + "/CydiaIcon.png"
                    AsyncImage(
                        model = iconUrl,
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier
                            .size(42.dp)
                            .clip(RoundedCornerShape(12.dp))
                    )
                }
            }
            Spacer(Modifier.size(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = source.label,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 15.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    if (source.id == "default") {
                        Spacer(Modifier.size(6.dp))
                        PillBadge("预置", MaterialTheme.colorScheme.primary)
                    }
                }
                Spacer(Modifier.height(2.dp))
                Text(
                    text = source.baseUrl,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            IconButton(onClick = onDelete) {
                Icon(
                    imageVector = Icons.Default.Delete,
                    contentDescription = "删除软件源",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

@Composable
private fun AddSourceDialog(
    vm: AppViewModel,
    onDismiss: () -> Unit
) {
    var label by remember { mutableStateOf("") }
    var url by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("添加软件源") },
        text = {
            Column {
                OutlinedTextField(
                    value = label,
                    onValueChange = { label = it },
                    label = { Text("标签（可不填，如 大飞鱼源）") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                Spacer(Modifier.height(10.dp))
                OutlinedTextField(
                    value = url,
                    onValueChange = {
                        url = it
                        error = null
                    },
                    label = { Text("源地址（https://...）") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    text = "适用于越狱源 / Sileo、Cydia 源（常见 .deb），也支持其他提供 Packages 或 Packages.gz 的第三方源。包的 Filename 需能通过「源地址 + / + Filename」直接访问。",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                if (!error.isNullOrBlank()) {
                    Spacer(Modifier.height(6.dp))
                    Text(error.orEmpty(), color = MaterialTheme.colorScheme.error, fontSize = 12.sp)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                val err = vm.addSource(label, url)
                if (err == null) onDismiss() else error = err
            }) {
                Text("保存")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("取消")
            }
        }
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SourceDetailScreen(
    vm: AppViewModel,
    source: RepoSource,
    onBack: () -> Unit
) {
    BackHandler { onBack() }

    val context = LocalContext.current
    val downloads by vm.downloads.collectAsState()
    var packages by remember { mutableStateOf<List<SourcePackage>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var reloadKey by remember { mutableIntStateOf(0) }
    var query by rememberSaveable { mutableStateOf("") }
    val install = rememberApkInstaller()

    LaunchedEffect(source.id, reloadKey) {
        loading = true
        error = null
        vm.fetchSourcePackages(source)
            .onSuccess { packages = it }
            .onFailure { e -> error = e.message ?: "解析失败" }
        loading = false
    }

    val filtered = remember(packages, query) {
        val q = query.trim().lowercase()
        if (q.isEmpty()) packages
        else packages.filter { pkg ->
            pkg.name.lowercase().contains(q) ||
                pkg.version.lowercase().contains(q) ||
                (pkg.description ?: "").lowercase().contains(q) ||
                pkg.filename.lowercase().contains(q) ||
                pkg.architecture.lowercase().contains(q)
        }
    }

    val groups = remember(filtered) {
        filtered.groupBy { it.name }
            .entries
            .sortedBy { it.key.lowercase() }
            .map { it.key to it.value }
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
                            text = source.label,
                            fontWeight = FontWeight.Bold,
                            fontSize = 17.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            text = source.baseUrl,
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
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            item {
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface)
                ) {
                    Column(modifier = Modifier.padding(14.dp)) {
                        Text("源信息", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Spacer(Modifier.height(4.dp))
                        Text(source.baseUrl, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                        Spacer(Modifier.height(6.dp))
                        when {
                            loading -> Row(verticalAlignment = Alignment.CenterVertically) {
                                CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp)
                                Spacer(Modifier.size(6.dp))
                                Text("正在读取索引 Packages…", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            !error.isNullOrBlank() -> Text(
                                "解析失败：${error.orEmpty()}",
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.error
                            )
                            else -> Text(
                                "已读取 ${packages.size} 个包文件",
                                fontSize = 12.sp,
                                color = Color(0xFF16A34A),
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }
                }
            }

            item {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("搜索包名、版本、描述或架构") },
                    singleLine = true,
                    shape = RoundedCornerShape(14.dp)
                )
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

            if (loading && packages.isEmpty()) {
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
            } else if (packages.isEmpty() && loading.not()) {
                item {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 40.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = if (!error.isNullOrBlank()) "同步失败，点右上角刷新重试" else "这个源里暂时没有包",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            } else {
                item {
                    Text(
                        text = "包列表（${groups.size} 个包名 · ${filtered.size} 个文件）",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                if (groups.isEmpty()) {
                    item {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 30.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                "没有匹配的包",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                } else {
                    items(groups, key = { it.first }) { (name, items) ->
                        PackageGroupCard(
                            name = name,
                            items = items,
                            source = source,
                            downloads = downloads,
                            vm = vm,
                            onInstall = install,
                            onShare = { path, fileName -> shareFile(context, path, fileName) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun PackageGroupCard(
    name: String,
    items: List<SourcePackage>,
    source: RepoSource,
    downloads: Map<String, DownloadState>,
    vm: AppViewModel,
    onInstall: (String) -> Unit,
    onShare: (String, String) -> Unit
) {
    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = name,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 14.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.size(6.dp))
                Text(
                    text = "${items.size} 个文件",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            items.forEachIndexed { index, pkg ->
                if (index > 0) {
                    Spacer(Modifier.height(9.dp))
                    HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f))
                    Spacer(Modifier.height(9.dp))
                }
                PackageItemRow(
                    pkg = pkg,
                    source = source,
                    state = downloads[vm.sourcePackageKey(source, pkg)],
                    vm = vm,
                    onInstall = onInstall,
                    onShare = onShare
                )
            }
        }
    }
}

private data class TagItem(val text: String, val color: Color)

private fun variantTags(pkg: SourcePackage): List<TagItem> {
    val desc = (pkg.description ?: "").lowercase()
    val file = pkg.filename.lowercase()
    val arch = pkg.architecture.lowercase()
    val tags = ArrayList<TagItem>()

    val mentionsRootHide = desc.contains("roothide") || desc.contains("root hide") || file.contains("roothide")
    val mentionsRootless = desc.contains("rootless") || desc.contains("无根") || file.contains("rootless")
    val mentionsRootful = desc.contains("rootful") || desc.contains("rooted") || desc.contains("影根") || file.contains("rootful")

    if (mentionsRootHide && mentionsRootless) {
        // 简介同时写「支持 rootless / roothide」时是兼容说明，实际变体按文件名或架构区分：
        // iphoneos-arm64e 对应 RootHide，iphoneos-arm64 对应 Rootless
        val isRootHideVariant = file.contains("roothide") || arch.contains("arm64e")
        tags.add(if (isRootHideVariant) TagItem("RootHide", Color(0xFFEA580C)) else TagItem("Rootless", Color(0xFF2563EB)))
    } else if (mentionsRootHide) {
        tags.add(TagItem("RootHide", Color(0xFFEA580C)))
    } else if (mentionsRootless) {
        tags.add(TagItem("Rootless", Color(0xFF2563EB)))
    } else if (mentionsRootful) {
        tags.add(TagItem("Rootful", Color(0xFF7C3AED)))
    }

    if (arch.contains("arm64e")) {
        tags.add(TagItem("arm64e", Color(0xFF0D9488)))
    } else if (arch == "iphoneos-arm64" || arch == "iphoneos-arm") {
        tags.add(TagItem(if (arch == "iphoneos-arm") "arm" else "arm64", Color(0xFF64748B)))
    } else if (arch.isNotEmpty()) {
        tags.add(TagItem(pkg.architecture, Color(0xFF64748B)))
    }
    return tags
}

@Composable
private fun PackageItemRow(
    pkg: SourcePackage,
    source: RepoSource,
    state: DownloadState?,
    vm: AppViewModel,
    onInstall: (String) -> Unit,
    onShare: (String, String) -> Unit
) {
    val tags = remember(pkg) { variantTags(pkg) }
    val isApk = assetKind(pkg.filename) == AssetKind.APK
    Column {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            Text(
                text = pkg.version,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold
            )
            tags.forEach { tag -> PillBadge(tag.text, tag.color) }
        }
        if (!pkg.description.isNullOrBlank()) {
            Spacer(Modifier.height(3.dp))
            Text(
                text = pkg.description,
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
        }
        Spacer(Modifier.height(2.dp))
        Text(
            text = pkg.filename,
            fontSize = 11.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
        Spacer(Modifier.height(7.dp))
        DownloadControl(
            state = state,
            isApk = isApk,
            onDownload = { vm.downloadSourcePackage(source, pkg) },
            onRetry = { vm.retrySourcePackage(source, pkg) },
            onInstall = onInstall,
            onShare = { path -> onShare(path, pkg.filename.substringAfterLast('/')) }
        )
    }
}