package com.packagehub.app.ui

import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.packagehub.app.AppViewModel
import com.packagehub.app.AssetKind
import com.packagehub.app.DownloadState
import com.packagehub.app.Release
import com.packagehub.app.Repo
import com.packagehub.app.assetKind
import com.packagehub.app.formatBytes
import com.packagehub.app.shareFile

private const val NETDISK_TAG = "netdisk"

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NetdiskScreen(
    vm: AppViewModel,
    onLogin: () -> Unit
) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("packagehub_prefs", Context.MODE_PRIVATE) }
    val token by vm.token.collectAsState()
    val repos by vm.repos.collectAsState()
    val reposLoading by vm.reposLoading.collectAsState()
    val downloads by vm.downloads.collectAsState()
    val install = rememberApkInstaller()

    var selectedName by remember { mutableStateOf(prefs.getString("netdisk_repo", "").orEmpty()) }
    var release by remember { mutableStateOf<Release?>(null) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var reloadKey by remember { mutableIntStateOf(0) }
    var showRepoPicker by remember { mutableStateOf(false) }

    val selectedRepo: Repo? = repos.firstOrNull { it.fullName == selectedName }
        ?: repos.firstOrNull { it.name.equals("Files", ignoreCase = true) }
        ?: repos.firstOrNull { it.name.equals("PackageHub", ignoreCase = true) }
        ?: repos.firstOrNull()

    LaunchedEffect(token) {
        if (!token.isNullOrBlank()) vm.loadRepos(force = true)
    }

    LaunchedEffect(repos.size, selectedName, token) {
        if (token.isNullOrBlank()) return@LaunchedEffect
        val chosen = selectedRepo ?: return@LaunchedEffect
        if (selectedName != chosen.fullName) {
            selectedName = chosen.fullName
            prefs.edit().putString("netdisk_repo", chosen.fullName).apply()
        }
    }

    LaunchedEffect(selectedRepo?.fullName, token, reloadKey) {
        val repo = selectedRepo
        if (token.isNullOrBlank() || repo == null) {
            release = null
            return@LaunchedEffect
        }
        loading = true
        error = null
        vm.fetchNetdiskRelease(repo)
            .onSuccess { release = it }
            .onFailure { error = it.message ?: "读取网盘文件失败" }
        loading = false
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                title = { Text("网盘", fontWeight = FontWeight.Bold) },
                actions = {
                    IconButton(
                        onClick = { reloadKey += 1 },
                        enabled = !loading && !token.isNullOrBlank()
                    ) {
                        Icon(Icons.Default.Refresh, contentDescription = "刷新")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background)
            )
        }
    ) { padding ->
        LazyColumn(
            modifier = Modifier.padding(padding),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            if (token.isNullOrBlank()) {
                item {
                    ElevatedCard(
                        shape = RoundedCornerShape(16.dp),
                        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(modifier = Modifier.padding(18.dp)) {
                            Text("登录后查看网盘", fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                            Spacer(Modifier.height(6.dp))
                            Text(
                                "网盘读取仓库 Files 的 Release 文件，当前 Android 端只支持查看和下载，不支持上传或删除。",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            Spacer(Modifier.height(12.dp))
                            Button(onClick = onLogin) { Text("登录 GitHub") }
                        }
                    }
                }
                return@LazyColumn
            }

            if (reposLoading && repos.isEmpty()) {
                item {
                    Box(modifier = Modifier.fillMaxWidth().padding(vertical = 60.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator()
                    }
                }
                return@LazyColumn
            }

            item {
                val repo = selectedRepo
                ElevatedCard(
                    shape = RoundedCornerShape(18.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(16.dp)) {
                        if (repo == null) {
                            Text("还没有可用仓库", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                            Spacer(Modifier.height(4.dp))
                            Text("请先在 GitHub 创建仓库（例如 Files），再回来刷新。", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        } else {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Surface(
                                    shape = RoundedCornerShape(12.dp),
                                    color = MaterialTheme.colorScheme.primaryContainer,
                                    modifier = Modifier.size(44.dp)
                                ) {
                                    Box(contentAlignment = Alignment.Center) { Text("☁️", fontSize = 20.sp) }
                                }
                                Spacer(Modifier.size(12.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(repo.name, fontWeight = FontWeight.Bold, fontSize = 18.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Text(repo.fullName, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                                Surface(
                                    shape = RoundedCornerShape(8.dp),
                                    color = MaterialTheme.colorScheme.surfaceVariant
                                ) {
                                    Text(
                                        if (repo.isPrivate) "私有" else "公开",
                                        fontSize = 11.sp,
                                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp)
                                    )
                                }
                            }
                            Spacer(Modifier.height(12.dp))
                            val assets = release?.assets.orEmpty()
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                                MiniStat("${assets.size}", "文件", Modifier.weight(1f))
                                MiniStat(formatBytes(assets.sumOf { it.size }), "已用空间", Modifier.weight(1f))
                            }
                            Spacer(Modifier.height(12.dp))
                            OutlinedButton(
                                onClick = { showRepoPicker = true },
                                modifier = Modifier.fillMaxWidth()
                            ) { Text("切换仓库") }
                        }
                    }
                }
            }

            item {
                Surface(
                    color = MaterialTheme.colorScheme.primary.copy(alpha = 0.08f),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = "Android 网盘当前只开通下载：文件来自仓库 Release（tag：$NETDISK_TAG），不上传、不删除、不新建 Release。",
                        fontSize = 12.sp,
                        lineHeight = 18.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(12.dp)
                    )
                }
            }

            if (!error.isNullOrBlank()) {
                item {
                    Surface(
                        color = MaterialTheme.colorScheme.error.copy(alpha = 0.08f),
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                text = error.orEmpty(),
                                color = MaterialTheme.colorScheme.error,
                                fontSize = 12.sp,
                                modifier = Modifier.weight(1f).padding(start = 12.dp)
                            )
                            TextButton(onClick = { reloadKey += 1 }) { Text("重试") }
                        }
                    }
                }
            }

            if (loading && release == null) {
                item {
                    Box(modifier = Modifier.fillMaxWidth().padding(vertical = 50.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator()
                    }
                }
            } else if (selectedRepo != null && release == null && error.isNullOrBlank()) {
                item {
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.surface,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(modifier = Modifier.padding(16.dp)) {
                            Text("这个仓库的网盘还是空的", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                            Spacer(Modifier.height(4.dp))
                            Text("在 iOS 端或 GitHub 的 $NETDISK_TAG Release 里上传文件后，这里会显示可下载列表。", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            } else if (selectedRepo != null) {
                val repo = selectedRepo
                val assets = release?.assets.orEmpty()
                if (assets.isEmpty()) {
                    item {
                        Surface(
                            shape = RoundedCornerShape(14.dp),
                            color = MaterialTheme.colorScheme.surface,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(
                                "这个 Release 里还没有可下载文件",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(16.dp)
                            )
                        }
                    }
                } else {
                    items(assets, key = { it.id }) { asset ->
                        val dl: DownloadState? = downloads[vm.assetKey(asset)]
                        ElevatedCard(
                            shape = RoundedCornerShape(16.dp),
                            colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Column(modifier = Modifier.padding(14.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        when (asset.kind) {
                                            AssetKind.APK -> "🤖"
                                            AssetKind.DEB -> "📦"
                                            AssetKind.IPA -> "🍎"
                                            AssetKind.OTHER -> "📄"
                                        },
                                        fontSize = 18.sp
                                    )
                                    Spacer(Modifier.size(10.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(asset.displayName, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                        Spacer(Modifier.height(2.dp))
                                        Text(formatBytes(asset.size), fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    }
                                }
                                Spacer(Modifier.height(10.dp))
                                DownloadControl(
                                    state = dl,
                                    isApk = asset.kind == AssetKind.APK,
                                    onDownload = { vm.downloadAsset(repo, asset) },
                                    onRetry = { vm.downloadAsset(repo, asset) },
                                    onInstall = install,
                                    onShare = { path -> shareFile(context, path, asset.displayName) }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    if (showRepoPicker) {
        AlertDialog(
            onDismissRequest = { showRepoPicker = false },
            title = { Text("选择网盘仓库") },
            text = {
                Column(modifier = Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                    if (repos.isEmpty()) {
                        Text("没有可选仓库", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    } else {
                        repos.forEachIndexed { index, repo ->
                            if (index > 0) HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.25f))
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable {
                                        selectedName = repo.fullName
                                        prefs.edit().putString("netdisk_repo", repo.fullName).apply()
                                        showRepoPicker = false
                                    }
                                    .padding(vertical = 10.dp)
                            ) {
                                Text(
                                    text = repo.fullName,
                                    fontWeight = if (repo.fullName == selectedName) FontWeight.Bold else FontWeight.Normal,
                                    fontSize = 14.sp,
                                    color = if (repo.fullName == selectedName) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface
                                )
                                if (!repo.description.isNullOrBlank()) {
                                    Text(repo.description, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { showRepoPicker = false }) { Text("关闭") }
            }
        )
    }
}

@Composable
private fun MiniStat(value: String, label: String, modifier: Modifier = Modifier) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f),
        modifier = modifier
    ) {
        Column(modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp)) {
            Text(value, fontWeight = FontWeight.Bold, fontSize = 15.sp)
            Text(label, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}