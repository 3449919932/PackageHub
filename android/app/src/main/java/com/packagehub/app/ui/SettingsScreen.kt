package com.packagehub.app.ui

import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.packagehub.app.Api
import com.packagehub.app.AppViewModel
import com.packagehub.app.DownloadStatus
import com.packagehub.app.GitHubUser
import com.packagehub.app.Repo
import com.packagehub.app.ReleaseAsset
import com.packagehub.app.formatBytes
import com.packagehub.app.formatResetTime
import com.packagehub.app.openUrl
import kotlinx.coroutines.launch

@Composable
private fun DownloadManagerSettingRow(
    vm: AppViewModel,
    onClick: () -> Unit
) {
    val context = LocalContext.current
    val downloadsState = vm.downloads.collectAsState()
    val doneCount by remember {
        derivedStateOf {
            downloadsState.value.values.count { it.status == DownloadStatus.DONE }
        }
    }
    val summary = remember(doneCount) {
        val items = listDownloadedFiles(context)
        items.size to items.sumOf { it.size }
    }
    SettingRow(
        title = "下载管理",
        subtitle = "已下载 ${summary.first} 个文件 · ${formatBytes(summary.second)}",
        onClick = onClick
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    vm: AppViewModel,
    onLogin: () -> Unit
) {
    val context = LocalContext.current
    val token by vm.token.collectAsState()
    val user by vm.user.collectAsState()
    val showRateLimit by vm.showRateLimit.collectAsState()
    val rateLimit by vm.rateLimit.collectAsState()
    val autoVerify by vm.autoVerify.collectAsState()
    val appLockEnabled by vm.appLockEnabled.collectAsState()
    val clientId by vm.clientId.collectAsState()

    var showLogoutConfirm by remember { mutableStateOf(false) }
    var showHelp by remember { mutableStateOf(false) }
    var showAbout by remember { mutableStateOf(false) }
    var showClientDialog by remember { mutableStateOf(false) }
    var configMessage by remember { mutableStateOf<String?>(null) }
    var showLockDialog by remember { mutableStateOf(false) }
    var showDownloadsManager by remember { mutableStateOf(false) }
    var pinInput by remember { mutableStateOf("") }
    var pinError by remember { mutableStateOf<String?>(null) }

    val exportLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/json")
    ) { uri ->
        if (uri != null) {
            try {
                context.contentResolver.openOutputStream(uri)?.use { out ->
                    out.write(vm.exportConfigJson().toByteArray(Charsets.UTF_8))
                }
                configMessage = "配置已导出（不含登录令牌）"
            } catch (e: Exception) {
                configMessage = "导出失败：${e.message ?: "无法写入文件"}"
            }
        }
    }
    val importLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            try {
                val raw = context.contentResolver.openInputStream(uri)?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
                if (raw.isNullOrBlank()) {
                    configMessage = "导入失败：文件是空的"
                } else {
                    val err = vm.importConfigJson(raw)
                    configMessage = err ?: "配置已导入，软件源和开关已恢复"
                }
            } catch (e: Exception) {
                configMessage = "导入失败：${e.message ?: "无法读取文件"}"
            }
        }
    }

    val scope = rememberCoroutineScope()
    val apkInstaller = rememberApkInstaller()
    val updateRepo = remember {
        Repo(name = "PackageHub", fullName = "3449919932/PackageHub", isPrivate = true)
    }
    val currentVersion = remember {
        try {
            context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: "1.0.8"
        } catch (_: Exception) {
            "1.0.8"
        }
    }
    var updateChecking by remember { mutableStateOf(false) }
    var updateError by remember { mutableStateOf<String?>(null) }
    var updateMessage by remember { mutableStateOf<String?>(null) }
    var newestAsset by remember { mutableStateOf<ReleaseAsset?>(null) }
    var newestVersion by remember { mutableStateOf<String?>(null) }
    var showUpdateDialog by remember { mutableStateOf(false) }

    fun checkForUpdate() {
        if (updateChecking) return
        updateChecking = true
        updateError = null
        updateMessage = null
        scope.launch {
            try {
                val t = token
                if (t.isNullOrBlank()) {
                    updateError = "请先登录 GitHub 后再检查更新"
                } else {
                    val releases = Api.releases(t, "3449919932", "PackageHub")
                    val rel = releases.firstOrNull { it.tagName == "ci-latest" }
                        ?: releases.firstOrNull { !it.draft }
                    val apk = rel?.assets
                        ?.filter { it.name.endsWith(".apk", ignoreCase = true) }
                        ?.maxByOrNull { versionScore(it.name) }
                    if (apk == null) {
                        updateError = "Release 里没有找到 Android 安装包"
                    } else {
                        val latestVersion = parseVersionNumbers(apk.name).joinToString(".")
                        if (latestVersion.isNotBlank() && isNewerVersion(latestVersion, currentVersion)) {
                            newestAsset = apk
                            newestVersion = latestVersion
                            showUpdateDialog = true
                        } else {
                            newestAsset = null
                            newestVersion = null
                            updateMessage = "当前已是最新版本 v$currentVersion"
                        }
                    }
                }
            } catch (e: Exception) {
                updateError = e.message ?: "检查更新失败"
            } finally {
                updateChecking = false
            }
        }
    }

    LaunchedEffect(token) {
        if (!token.isNullOrBlank() && updateMessage == null && updateError == null && !updateChecking) {
            checkForUpdate()
        }
    }

    if (showDownloadsManager) {
        DownloadsManagerScreen(onBack = { showDownloadsManager = false })
        return
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                title = { Text("设置", fontWeight = FontWeight.Bold) },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                )
            )
        }
    ) { padding ->
        LazyColumn(
            modifier = Modifier.padding(padding),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            item { SectionLabel("账号") }
            item {
                if (user != null) {
                    ProfileCard(
                        user = user!!,
                        onOpenProfile = { url -> openUrl(context, url) },
                        onLogout = { showLogoutConfirm = true }
                    )
                } else if (token != null) {
                    ElevatedCard(
                        shape = RoundedCornerShape(16.dp),
                        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface)
                    ) {
                        Column(modifier = Modifier.padding(14.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                ProfileAvatar(null, 48.dp)
                                Spacer(Modifier.width(12.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text("已登录 GitHub", fontWeight = FontWeight.SemiBold)
                                    Text("正在获取个人资料…", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                            }
                            Spacer(Modifier.height(6.dp))
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.End
                            ) {
                                TextButton(onClick = { showLogoutConfirm = true }) {
                                    Text("退出登录", color = MaterialTheme.colorScheme.error)
                                }
                            }
                        }
                    }
                } else {
                    ElevatedCard(
                        shape = RoundedCornerShape(16.dp),
                        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(modifier = Modifier.padding(16.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                ProfileAvatar(null, 48.dp)
                                Spacer(Modifier.width(12.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text("未登录", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                                    Text(
                                        "登录后可查看自己的项目与 Release",
                                        fontSize = 12.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                            Spacer(Modifier.height(12.dp))
                            Button(
                                onClick = onLogin,
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(12.dp)
                            ) {
                                Text("登录 GitHub")
                            }
                        }
                    }
                }
            }

            item { SectionLabel("API 与缓存") }
            item {
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column {
                        SwitchRow(
                            title = "显示 API 剩余配额",
                            checked = showRateLimit,
                            onCheckedChange = { vm.setShowRateLimit(it) }
                        )
                        if (showRateLimit) {
                            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                            Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
                                val info = rateLimit
                                if (info != null) {
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Text(
                                            text = "剩余 ${info.remaining} / ${info.limit}",
                                            fontSize = 13.sp,
                                            fontWeight = FontWeight.Medium,
                                            modifier = Modifier.weight(1f)
                                        )
                                        Text(
                                            text = "重置于 ${formatResetTime(info.resetEpoch)}",
                                            fontSize = 11.sp,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                } else {
                                    Text(
                                        text = "暂无配额数据，发起一次 GitHub 请求后显示",
                                        fontSize = 12.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }
            }

            item { SectionLabel("下载行为") }
            item {
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column {
                        DownloadManagerSettingRow(
                            vm = vm,
                            onClick = { showDownloadsManager = true }
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                        SwitchRow(
                            title = "下载后自动校验 SHA256",
                            checked = autoVerify,
                            onCheckedChange = { vm.setAutoVerify(it) }
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                        Text(
                            text = "Release 附件或软件源提供 SHA256 时会自动校验；校验失败会删除临时文件，不会保留损坏的安装包。",
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)
                        )
                    }
                }
            }

            item { SectionLabel("配置备份") }
            item {
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column {
                        SettingRow(
                            title = "导出配置",
                            subtitle = "保存软件源列表与设置项（不包含 GitHub 登录令牌）",
                            onClick = { exportLauncher.launch("packagehub-backup.json") }
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                        SettingRow(
                            title = "导入配置",
                            subtitle = "从备份文件恢复软件源与设置项",
                            onClick = { importLauncher.launch(arrayOf("*/*")) }
                        )
                        if (!configMessage.isNullOrBlank()) {
                            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                            Text(
                                text = configMessage.orEmpty(),
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)
                            )
                        }
                    }
                }
            }

            item { SectionLabel("隐私与安全") }
            item {
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column {
                        SettingRow(
                            title = "应用锁 PIN",
                            subtitle = if (appLockEnabled) "已开启 · 下次启动需要输入 PIN 解锁" else "未开启",
                            onClick = {
                                pinInput = ""
                                pinError = null
                                showLockDialog = true
                            }
                        )
                    }
                }
            }

            item { SectionLabel("软件更新") }
            item {
                // 只在这个 item 内订阅下载进度，避免每 200ms 的进度刷新重绘整个设置页。
                val downloads by vm.downloads.collectAsState()
                val asset = newestAsset
                val dl = asset?.let { downloads[vm.assetKey(it)] }
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column {
                        SettingRow(
                            title = "检查更新",
                            subtitle = if (updateChecking) "正在检查更新…" else "当前版本 v$currentVersion",
                            onClick = { checkForUpdate() }
                        )
                        if (!updateError.isNullOrBlank()) {
                            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                            Text(
                                text = updateError!!,
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.error,
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)
                            )
                        }
                        if (!updateMessage.isNullOrBlank()) {
                            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                            Text(
                                text = updateMessage!!,
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)
                            )
                        }
                        if (asset != null) {
                            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                            Column(
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Text(
                                    text = "发现新版本 v${newestVersion ?: parseVersionNumbers(asset.name).joinToString(".")}",
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                                Text(
                                    text = "${asset.name} · ${formatBytes(asset.size)}",
                                    fontSize = 11.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                                if (dl == null) {
                                    Button(
                                        onClick = { vm.downloadAsset(updateRepo, asset) },
                                        shape = RoundedCornerShape(10.dp),
                                        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp)
                                    ) {
                                        Text("下载完整安装包")
                                    }
                                } else {
                                    when (dl.status) {
                                        DownloadStatus.RUNNING -> {
                                            Text(
                                                text = "正在下载更新 ${(dl.progress * 100).toInt().coerceIn(0, 100)}%…",
                                                fontSize = 12.sp,
                                                color = MaterialTheme.colorScheme.primary
                                            )
                                        }
                                        DownloadStatus.DONE -> {
                                            Text(
                                                text = "安装包已下载，点击安装即可覆盖更新",
                                                fontSize = 11.sp,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant
                                            )
                                            Button(
                                                onClick = { dl.path?.let { apkInstaller(it) } },
                                                shape = RoundedCornerShape(10.dp),
                                                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp)
                                            ) {
                                                Text("安装更新")
                                            }
                                        }
                                        DownloadStatus.FAILED -> {
                                            Text(
                                                text = "下载失败：${dl.message ?: "未知错误"}",
                                                fontSize = 12.sp,
                                                color = MaterialTheme.colorScheme.error
                                            )
                                            TextButton(onClick = { vm.downloadAsset(updateRepo, asset) }) {
                                                Text("重新下载")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            item { SectionLabel("关于") }
            item {
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column {
                        SettingRow(
                            title = "使用说明",
                            subtitle = "功能入口与下载安装说明",
                            onClick = { showHelp = true }
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                        SettingRow(
                            title = "OAuth Client ID",
                            subtitle = if (clientId.isBlank()) "内置默认（推荐）" else clientId,
                            onClick = { showClientDialog = true }
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
                        SettingRow(
                            title = "关于 PackageHub",
                            subtitle = "Android 版 v$currentVersion",
                            onClick = { showAbout = true }
                        )
                    }
                }
            }

            item {
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "PackageHub Android · 作者：大飞鱼 © 2026",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.fillMaxWidth()
                )
            }
        }
    }

    if (showLogoutConfirm) {
        AlertDialog(
            onDismissRequest = { showLogoutConfirm = false },
            title = { Text("退出登录？") },
            text = { Text("退出后需要重新通过 GitHub 授权登录；本机已下载的文件不会删除。") },
            confirmButton = {
                TextButton(onClick = {
                    showLogoutConfirm = false
                    vm.logout()
                }) {
                    Text("退出登录", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { showLogoutConfirm = false }) {
                    Text("取消")
                }
            }
        )
    }

    if (showUpdateDialog) {
        val asset = newestAsset
        AlertDialog(
            onDismissRequest = { showUpdateDialog = false },
            title = { Text("发现新版本") },
            text = {
                Text(
                    "检测到 Android 版 v${newestVersion ?: ""}，当前版本 v$currentVersion。是否下载完整 APK 覆盖更新？",
                    fontSize = 13.sp,
                    lineHeight = 19.sp
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    showUpdateDialog = false
                    if (asset != null) vm.downloadAsset(updateRepo, asset)
                }) {
                    Text("下载更新")
                }
            },
            dismissButton = {
                TextButton(onClick = { showUpdateDialog = false }) {
                    Text("稍后")
                }
            }
        )
    }

    if (showHelp) {
        AlertDialog(
            onDismissRequest = { showHelp = false },
            title = { Text("使用说明") },
            text = {
                Column(
                    modifier = Modifier
                        .heightIn(max = 420.dp)
                        .verticalScroll(rememberScrollState())
                ) {
                    Text(
                        text = helpText(),
                        fontSize = 13.sp,
                        lineHeight = 20.sp
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = { showHelp = false }) {
                    Text("知道了")
                }
            }
        )
    }

    if (showAbout) {
        AlertDialog(
            onDismissRequest = { showAbout = false },
            title = { Text("关于 PackageHub") },
            text = {
                Text(
                    text = "PackageHub Android 版 v$currentVersion\n\n管理 GitHub 项目、查看说明与源码、下载安装 Release 附件、浏览软件源和发现开源项目。\n\n作者：大飞鱼 © 2026",
                    fontSize = 13.sp,
                    lineHeight = 20.sp
                )
            },
            confirmButton = {
                TextButton(onClick = { showAbout = false }) {
                    Text("关闭")
                }
            }
        )
    }

    if (showLockDialog) {
        if (appLockEnabled) {
            AlertDialog(
                onDismissRequest = { showLockDialog = false },
                title = { Text("关闭应用锁？") },
                text = { Text("关闭后重新打开 PackageHub 将不再需要输入 PIN。") },
                confirmButton = {
                    TextButton(onClick = {
                        vm.disableAppLock()
                        showLockDialog = false
                    }) { Text("关闭应用锁", color = MaterialTheme.colorScheme.error) }
                },
                dismissButton = {
                    TextButton(onClick = { showLockDialog = false }) { Text("取消") }
                }
            )
        } else {
            AlertDialog(
                onDismissRequest = { showLockDialog = false },
                title = { Text("设置应用锁 PIN") },
                text = {
                    Column {
                        Text(
                            text = "设置 4-8 位数字 PIN，之后每次启动 PackageHub 都需要输入解锁。PIN 只保存在本机。",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        Spacer(Modifier.height(10.dp))
                        OutlinedTextField(
                            value = pinInput,
                            onValueChange = { pinInput = it.filter { c -> c.isDigit() }.take(8); pinError = null },
                            label = { Text("PIN（4-8 位数字）") },
                            singleLine = true,
                            visualTransformation = PasswordVisualTransformation(),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
                            modifier = Modifier.fillMaxWidth()
                        )
                        if (!pinError.isNullOrBlank()) {
                            Spacer(Modifier.height(6.dp))
                            Text(pinError.orEmpty(), color = MaterialTheme.colorScheme.error, fontSize = 12.sp)
                        }
                    }
                },
                confirmButton = {
                    TextButton(onClick = {
                        val err = vm.setAppLockPin(pinInput)
                        if (err == null) showLockDialog = false else pinError = err
                    }) { Text("开启应用锁") }
                },
                dismissButton = {
                    TextButton(onClick = { showLockDialog = false }) { Text("取消") }
                }
            )
        }
    }

    if (showClientDialog) {
        var input by remember { mutableStateOf(clientId) }
        AlertDialog(
            onDismissRequest = { showClientDialog = false },
            title = { Text("OAuth Client ID") },
            text = {
                Column {
                    Text(
                        text = "默认使用内置 GitHub OAuth App（已开启 Device Flow）。只有换成自己的 OAuth App 时才需要修改；留空或恢复默认即可回到内置值。",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Spacer(Modifier.height(10.dp))
                    OutlinedTextField(
                        value = input,
                        onValueChange = { input = it },
                        label = { Text("自定义 Client ID") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    Spacer(Modifier.height(6.dp))
                    Text(
                        text = "当前生效：${vm.effectiveClientId}",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    vm.saveClientId(input)
                    showClientDialog = false
                }) {
                    Text("保存")
                }
            },
            dismissButton = {
                Row {
                    TextButton(onClick = {
                        vm.resetClientId()
                        showClientDialog = false
                    }) {
                        Text("恢复默认")
                    }
                    TextButton(onClick = { showClientDialog = false }) {
                        Text("取消")
                    }
                }
            }
        )
    }
}

private fun helpText(): String = """
• 项目：登录 GitHub 后可查看自己的全部仓库，支持本地搜索和「全部 / 私有 / 公开」筛选；点进项目可查看说明（README）、逐层只读浏览源码与文件、下载项目源码 ZIP，并下载安装 Release 附件。
• Release 下载安装：点「下载 APK」下载安装包；下载完成后点「安装」，首次需要允许 PackageHub「安装未知应用」。其他格式文件可点「分享 / 打开」。
• 下载管理：设置 → 下载管理可查看全部已下载文件、重新安装 APK、分享/打开或删除本地文件。
• 软件源：用于添加越狱源（Sileo / Cydia 等）或其他提供 Packages / Packages.gz 的第三方源；首次启动预置了「大飞鱼源」，可删除或自行添加。同步后可搜索包名、查看版本/架构标签并下载。
• 发现开源：输入关键词搜索公开仓库，或粘贴 GitHub 链接 / owner/repo 直接打开，可查看仓库信息、顶层文件、README 和 Release 附件。
• 登录：使用 GitHub 官方 Device Flow，验证码只在浏览器中授权，令牌仅保存在本机；可在设置里退出登录或更换 OAuth Client ID。
• 下载校验：设置里默认开启「下载后自动校验 SHA256」，源或 Release 提供摘要时会自动核对文件完整性。
• 网盘：读取指定仓库的 netdisk Release，只提供文件查看和下载，不提供上传或删除。
• 配置备份与应用锁：设置里可以导出 / 导入软件源与设置项（不包含登录令牌），也可以设置 4-8 位数字 PIN 应用锁。
• 应用更新：设置页会自动检查新版本，找到新 APK 后可直接在 App 内下载并拉起安装覆盖更新。
""".trimIndent()

private fun parseVersionNumbers(text: String): List<Int> {
    val match = Regex("v?(\\d+(?:\\.\\d+)+)", RegexOption.IGNORE_CASE).find(text) ?: return emptyList()
    return match.groupValues[1].split(".").mapNotNull { it.toIntOrNull() }
}

private fun versionScore(text: String): Long {
    val parts = parseVersionNumbers(text)
    if (parts.isEmpty()) return -1L
    var score = 0L
    for (i in 0 until 4) {
        val part = parts.getOrElse(i) { 0 }.coerceIn(0, 999)
        score = score * 1000 + part
    }
    return score
}

private fun isNewerVersion(latest: String, current: String): Boolean {
    val a = parseVersionNumbers(latest)
    val b = parseVersionNumbers(current)
    if (a.isEmpty()) return false
    val count = maxOf(a.size, b.size)
    for (i in 0 until count) {
        val x = a.getOrElse(i) { 0 }
        val y = b.getOrElse(i) { 0 }
        if (x != y) return x > y
    }
    return false
}

@Composable
private fun SectionLabel(text: String) {
    Text(
        text = text,
        fontSize = 12.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        fontWeight = FontWeight.Medium,
        modifier = Modifier.padding(start = 4.dp, top = 6.dp)
    )
}

@Composable
private fun ProfileCard(
    user: GitHubUser,
    onOpenProfile: (String) -> Unit,
    onLogout: () -> Unit
) {
    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.Top) {
                ProfileAvatar(user.avatarUrl, 58.dp)
                Spacer(Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    val displayName = user.name?.trim().orEmpty().ifBlank { user.login }
                    Text(
                        text = displayName,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 17.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    if (displayName != user.login && user.login.isNotBlank()) {
                        Text(
                            text = "@${user.login}",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    if (!user.bio.isNullOrBlank()) {
                        Spacer(Modifier.height(3.dp))
                        Text(
                            text = user.bio,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 3,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    if (user.publicRepos != null || user.followers != null || user.following != null) {
                        Spacer(Modifier.height(5.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            if (user.publicRepos != null) {
                                Text("仓库 ${user.publicRepos}", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            if (user.followers != null) {
                                Text("关注者 ${user.followers}", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            if (user.following != null) {
                                Text("正在关注 ${user.following}", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                    if (!user.htmlUrl.isNullOrBlank()) {
                        Spacer(Modifier.height(4.dp))
                        TextButton(
                            onClick = { onOpenProfile(user.htmlUrl) },
                            contentPadding = PaddingValues(0.dp)
                        ) {
                            Text("打开 GitHub 主页", fontSize = 12.sp)
                        }
                    }
                }
            }
            Spacer(Modifier.height(4.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.3f))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End
            ) {
                TextButton(onClick = onLogout) {
                    Text("退出登录", color = MaterialTheme.colorScheme.error)
                }
            }
        }
    }
}

@Composable
private fun SwitchRow(
    title: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 6.dp)
    ) {
        Text(
            text = title,
            fontSize = 14.sp,
            modifier = Modifier.weight(1f)
        )
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

@Composable
private fun SettingRow(
    title: String,
    subtitle: String,
    onClick: () -> Unit
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 11.dp)
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(title, fontSize = 14.sp)
            if (subtitle.isNotBlank()) {
                Text(
                    text = subtitle,
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
        Spacer(Modifier.width(8.dp))
        Text("›", fontSize = 18.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}