package com.packagehub.app.ui

import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Refresh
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
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.packagehub.app.AppViewModel
import com.packagehub.app.ReadmeTranslationService
import com.packagehub.app.Repo
import com.packagehub.app.RepoContentItem
import com.packagehub.app.formatBytes
import com.packagehub.app.openUrl
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReadmeViewerScreen(
    vm: AppViewModel,
    repo: Repo,
    description: String?,
    onBack: () -> Unit
) {
    BackHandler { onBack() }
    val context = LocalContext.current
    val token by vm.token.collectAsState()
    val scope = rememberCoroutineScope()
    var readme by remember { mutableStateOf<String?>(null) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var reloadKey by remember { mutableIntStateOf(0) }
    var translated by remember(repo.fullName) { mutableStateOf<String?>(null) }
    var showTranslated by remember(repo.fullName) { mutableStateOf(false) }
    var translating by remember(repo.fullName) { mutableStateOf(false) }
    var translateError by remember(repo.fullName) { mutableStateOf<String?>(null) }

    LaunchedEffect(repo.fullName, reloadKey) {
        loading = true
        error = null
        translated = null
        showTranslated = false
        translateError = null
        vm.fetchRepoReadme(repo)
            .onSuccess { readme = it }
            .onFailure { error = it.message ?: "读取说明失败" }
        loading = false
    }

    fun toggleTranslation() {
        if (!readme.isNullOrBlank() && !translating) {
            if (translated != null) {
                showTranslated = !showTranslated
                translateError = null
            } else {
                translating = true
                translateError = null
                scope.launch {
                    try {
                        val result = ReadmeTranslationService.translateToSimplifiedChinese(readme.orEmpty())
                        translated = result
                        showTranslated = true
                    } catch (e: Exception) {
                        translateError = e.message ?: "翻译失败，请稍后再试"
                    } finally {
                        translating = false
                    }
                }
            }
        }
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
                title = { Text("项目说明", fontWeight = FontWeight.Bold, fontSize = 18.sp) },
                actions = {
                    if (!readme.isNullOrBlank()) {
                        TextButton(
                            enabled = !loading && !translating,
                            onClick = { toggleTranslation() }
                        ) {
                            if (translating) {
                                CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp)
                                Spacer(Modifier.size(5.dp))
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
                    IconButton(onClick = { reloadKey += 1 }, enabled = !loading) {
                        Icon(Icons.Default.Refresh, contentDescription = "刷新")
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
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface)
                ) {
                    Column(modifier = Modifier.padding(16.dp)) {
                        Text(repo.fullName, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                        if (!description.isNullOrBlank()) {
                            Spacer(Modifier.height(6.dp))
                            Text(description, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Spacer(Modifier.height(10.dp))
                        OutlinedButton(onClick = { repo.htmlUrl?.let { openUrl(context, it) } }) {
                            Text("在 GitHub 上打开")
                        }
                    }
                }
            }
            item {
                ElevatedCard(
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(16.dp)) {
                        when {
                            loading -> Row(verticalAlignment = Alignment.CenterVertically) {
                                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                                Spacer(Modifier.size(8.dp))
                                Text("正在读取 README…", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            !error.isNullOrBlank() -> Column {
                                Text("读取说明失败：${error.orEmpty()}", fontSize = 13.sp, color = MaterialTheme.colorScheme.error)
                                Spacer(Modifier.height(6.dp))
                                TextButton(onClick = { reloadKey += 1 }) { Text("重试") }
                            }
                            readme.isNullOrBlank() -> Column {
                                Text("这个项目还没有 README 说明", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                                Spacer(Modifier.height(4.dp))
                                Text("当前 Android 端只读展示，可在 GitHub 网页维护 README。", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            else -> Column {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Text(
                                        text = if (showTranslated && translated != null) "README.md · 中文译文" else "README.md",
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = MaterialTheme.colorScheme.primary,
                                        modifier = Modifier.weight(1f)
                                    )
                                    if (translated != null) {
                                        Text(
                                            text = "机器翻译",
                                            fontSize = 10.sp,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                }
                                if (!translateError.isNullOrBlank()) {
                                    Spacer(Modifier.height(6.dp))
                                    Text(
                                        text = "翻译失败：${translateError.orEmpty()}",
                                        fontSize = 12.sp,
                                        color = MaterialTheme.colorScheme.error
                                    )
                                }
                                Spacer(Modifier.height(8.dp))
                                MarkdownReadmeView(
                                    text = if (showTranslated && translated != null) translated.orEmpty() else readme.orEmpty(),
                                    owner = repo.owner,
                                    repoName = repo.repoName,
                                    token = token
                                )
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
fun SourceBrowserScreen(
    vm: AppViewModel,
    repo: Repo,
    onBack: () -> Unit
) {
    var path by remember { mutableStateOf("") }
    var selectedFile by remember { mutableStateOf<String?>(null) }
    var items by remember { mutableStateOf<List<RepoContentItem>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var reloadKey by remember { mutableIntStateOf(0) }

    LaunchedEffect(repo.fullName, path, reloadKey) {
        loading = true
        error = null
        vm.fetchDirectory(repo, path)
            .onSuccess { items = it }
            .onFailure { error = it.message ?: "读取目录失败" }
        loading = false
    }

    val openFile = selectedFile
    if (openFile != null) {
        FileViewerScreen(
            vm = vm,
            repo = repo,
            path = openFile,
            onBack = { selectedFile = null }
        )
        return
    }

    val sorted = remember(items) {
        items.sortedWith(
            compareBy<RepoContentItem> { if (it.type == "dir") 0 else 1 }
                .thenBy { it.name.lowercase() }
        )
    }

    BackHandler {
        if (path.isNotBlank()) path = path.substringBeforeLast('/', "")
        else onBack()
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = {
                        if (path.isNotBlank()) path = path.substringBeforeLast('/', "")
                        else onBack()
                    }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                title = {
                    Column {
                        Text("源码与文件", fontWeight = FontWeight.Bold, fontSize = 18.sp)
                        Text(
                            text = if (path.isBlank()) repo.fullName else path,
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                },
                actions = {
                    IconButton(onClick = { reloadKey += 1 }, enabled = !loading) {
                        Icon(Icons.Default.Refresh, contentDescription = "刷新")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background)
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
                    color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.45f),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = "当前目录：/${path.ifBlank { "" }}\n点文件夹继续进入，点文件查看内容；Android 端只读浏览，不提供编辑或上传。",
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
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.padding(start = 12.dp, end = 4.dp, top = 4.dp, bottom = 4.dp)
                        ) {
                            Text(error.orEmpty(), color = MaterialTheme.colorScheme.error, fontSize = 12.sp, modifier = Modifier.weight(1f))
                            TextButton(onClick = { reloadKey += 1 }) { Text("重试") }
                        }
                    }
                }
            }
            if (loading) {
                item {
                    Box(modifier = Modifier.fillMaxWidth().padding(vertical = 50.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator()
                    }
                }
            } else if (sorted.isEmpty() && error.isNullOrBlank()) {
                item {
                    Box(modifier = Modifier.fillMaxWidth().padding(vertical = 40.dp), contentAlignment = Alignment.Center) {
                        Text("这个目录是空的", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            } else {
                items(sorted, key = { it.path }) { item ->
                    ElevatedCard(
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                if (item.type == "dir") path = item.path
                                else selectedFile = item.path
                            }
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 11.dp)
                        ) {
                            Text(if (item.type == "dir") "📁" else "📄", fontSize = 16.sp)
                            Spacer(Modifier.size(10.dp))
                            Text(
                                text = item.name,
                                fontSize = 13.sp,
                                fontWeight = if (item.type == "dir") FontWeight.SemiBold else FontWeight.Normal,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
                            if (item.type != "dir") {
                                Text(formatBytes(item.size), fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                }
            }
        }
    }
}

private fun looksBinary(text: String): Boolean {
    val sample = text.take(2000)
    return sample.contains('\u0000') || sample.count { it.code < 9 || (it.code in 14..31) } > 4
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FileViewerScreen(
    vm: AppViewModel,
    repo: Repo,
    path: String,
    onBack: () -> Unit
) {
    BackHandler { onBack() }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var file by remember { mutableStateOf<com.packagehub.app.RepoFileContent?>(null) }
    var draft by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var editing by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<String?>(null) }
    var reloadKey by remember { mutableIntStateOf(0) }

    LaunchedEffect(repo.fullName, path, reloadKey) {
        loading = true
        error = null
        vm.fetchFileContent(repo, path)
            .onSuccess { f ->
                file = f
                draft = f?.text.orEmpty()
                if (f == null) error = "文件不存在或无法读取"
            }
            .onFailure { error = it.message ?: "读取文件失败" }
        loading = false
    }

    val binary = file?.let { looksBinary(it.text) || it.size > 400_000 } == true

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
                    Text(path.substringAfterLast('/'), fontWeight = FontWeight.Bold, fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                },

                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background)
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .padding(16.dp)
        ) {
            if (loading) {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            } else if (!error.isNullOrBlank() && file == null) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
                    Text(error.orEmpty(), color = MaterialTheme.colorScheme.error, fontSize = 13.sp)
                    Spacer(Modifier.height(8.dp))
                    TextButton(onClick = { reloadKey += 1 }) { Text("重试") }
                }
            } else if (file != null) {
                Text("${file!!.path} · ${formatBytes(file!!.size)}", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (!status.isNullOrBlank()) {
                    Spacer(Modifier.height(6.dp))
                    Text(status.orEmpty(), fontSize = 12.sp, color = MaterialTheme.colorScheme.primary)
                }
                Spacer(Modifier.height(10.dp))
                if (binary) {
                    Column {
                        Text("这是二进制或较大的文件，App 内不直接预览。", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Spacer(Modifier.height(10.dp))
                        OutlinedButton(onClick = { repo.htmlUrl?.let { openUrl(context, it) } }) { Text("在 GitHub 上打开") }
                    }
                } else {
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.surface,
                        modifier = Modifier.fillMaxSize()
                    ) {
                        SelectionContainer {
                            Text(
                                text = file!!.text,
                                fontFamily = FontFamily.Monospace,
                                fontSize = 12.sp,
                                lineHeight = 18.sp,
                                modifier = Modifier
                                    .fillMaxSize()
                                    .verticalScroll(rememberScrollState())
                                    .padding(12.dp)
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EditReadmeScreen(
    vm: AppViewModel,
    repo: Repo,
    onSaved: () -> Unit,
    onBack: () -> Unit
) {
    BackHandler { onBack() }
    val scope = rememberCoroutineScope()
    var text by remember { mutableStateOf("") }
    var sha by remember { mutableStateOf<String?>(null) }
    var loading by remember { mutableStateOf(true) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(repo.fullName) {
        loading = true
        error = null
        vm.fetchFileContent(repo, "README.md")
            .onSuccess { f ->
                sha = f?.sha
                text = f?.text ?: "# ${repo.name}\n\n${repo.description ?: ""}\n"
            }
            .onFailure {
                sha = null
                text = "# ${repo.name}\n\n${repo.description ?: ""}\n"
            }
        loading = false
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack, enabled = !saving) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                title = { Text("编辑 README", fontWeight = FontWeight.Bold, fontSize = 18.sp) },
                actions = {
                    TextButton(
                        enabled = !loading && !saving,
                        onClick = {
                            saving = true
                            error = null
                            scope.launch {
                                vm.saveReadme(repo, text, sha)
                                    .onSuccess { saving = false; onSaved() }
                                    .onFailure { saving = false; error = "保存失败：${it.message ?: "未知错误"}" }
                            }
                        }
                    ) { Text(if (saving) "保存中…" else "保存") }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background)
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .padding(16.dp)
        ) {
            if (loading) {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            } else {
                if (!error.isNullOrBlank()) {
                    Text(error.orEmpty(), color = MaterialTheme.colorScheme.error, fontSize = 12.sp)
                    Spacer(Modifier.height(6.dp))
                }
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it },
                    enabled = !saving,
                    modifier = Modifier.fillMaxSize(),
                    textStyle = androidx.compose.ui.text.TextStyle(fontFamily = FontFamily.Monospace, fontSize = 12.sp, lineHeight = 18.sp)
                )
            }
        }
    }
}