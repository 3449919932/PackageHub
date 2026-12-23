package com.packagehub.app.ui

import android.content.Context
import android.widget.Toast
import androidx.activity.compose.BackHandler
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
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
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
import com.packagehub.app.downloadsRoot
import com.packagehub.app.formatBytes
import com.packagehub.app.installApk
import com.packagehub.app.shareFile
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

data class LocalDownloadItem(
    val file: File,
    val relativePath: String,
    val name: String,
    val size: Long,
    val modified: Long
)

fun listDownloadedFiles(context: Context): List<LocalDownloadItem> {
    val root = downloadsRoot(context)
    if (!root.exists()) return emptyList()
    return try {
        root.walkTopDown()
            .filter { it.isFile && !it.name.endsWith(".part", ignoreCase = true) }
            .map { file ->
                LocalDownloadItem(
                    file = file,
                    relativePath = try {
                        file.relativeTo(root).path
                    } catch (_: Exception) {
                        file.name
                    },
                    name = file.name,
                    size = file.length(),
                    modified = file.lastModified()
                )
            }
            .sortedByDescending { it.modified }
            .toList()
    } catch (_: Exception) {
        emptyList()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DownloadsManagerScreen(onBack: () -> Unit) {
    BackHandler { onBack() }
    val context = LocalContext.current
    var refreshKey by remember { mutableIntStateOf(0) }
    val files = remember(refreshKey) { listDownloadedFiles(context) }
    var pendingDelete by remember { mutableStateOf<LocalDownloadItem?>(null) }
    var showClearConfirm by remember { mutableStateOf(false) }
    val totalSize = files.sumOf { it.size }
    val dateFormat = remember { SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.getDefault()) }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                title = { Text("下载管理", fontWeight = FontWeight.Bold) },
                actions = {
                    IconButton(onClick = { refreshKey += 1 }) {
                        Icon(Icons.Default.Refresh, contentDescription = "刷新")
                    }
                },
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
            item {
                Text(
                    text = "共 ${files.size} 个文件 · ${formatBytes(totalSize)}",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 4.dp, vertical = 2.dp)
                )
            }

            if (files.isEmpty()) {
                item {
                    ElevatedCard(
                        shape = RoundedCornerShape(16.dp),
                        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(modifier = Modifier.padding(18.dp)) {
                            Text("还没有已下载的文件", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                            Spacer(Modifier.height(4.dp))
                            Text(
                                text = "在项目、网盘、软件源或设置里下载的文件都会保存在这里。",
                                fontSize = 12.sp,
                                lineHeight = 18.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }
            } else {
                items(files, key = { it.file.absolutePath }) { item ->
                    DownloadedFileCard(
                        item = item,
                        dateText = dateFormat.format(Date(item.modified)),
                        onInstall = {
                            try {
                                installApk(context, item.file.absolutePath)
                            } catch (e: Exception) {
                                Toast.makeText(context, "拉起安装失败：${e.message}", Toast.LENGTH_SHORT).show()
                            }
                        },
                        onShare = { shareFile(context, item.file.absolutePath, item.name) },
                        onDelete = { pendingDelete = item }
                    )
                }

                item {
                    TextButton(
                        onClick = { showClearConfirm = true },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("删除全部已下载文件", color = MaterialTheme.colorScheme.error)
                    }
                }
            }
        }
    }

    pendingDelete?.let { target ->
        AlertDialog(
            onDismissRequest = { pendingDelete = null },
            title = { Text("删除本地文件？") },
            text = { Text("会删除 ${target.name}，不会影响 GitHub 上的原文件。") },
            confirmButton = {
                TextButton(onClick = {
                    target.file.delete()
                    pendingDelete = null
                    refreshKey += 1
                }) {
                    Text("删除", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingDelete = null }) { Text("取消") }
            }
        )
    }

    if (showClearConfirm) {
        AlertDialog(
            onDismissRequest = { showClearConfirm = false },
            title = { Text("删除全部已下载文件？") },
            text = { Text("会删除本机下载目录里的 ${files.size} 个文件，共 ${formatBytes(totalSize)}，不能恢复。") },
            confirmButton = {
                TextButton(onClick = {
                    files.forEach { it.file.delete() }
                    showClearConfirm = false
                    refreshKey += 1
                }) {
                    Text("全部删除", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { showClearConfirm = false }) { Text("取消") }
            }
        )
    }
}

@Composable
private fun DownloadedFileCard(
    item: LocalDownloadItem,
    dateText: String,
    onInstall: () -> Unit,
    onShare: () -> Unit,
    onDelete: () -> Unit
) {
    val ext = item.name.substringAfterLast('.', "").lowercase()
    val isApk = ext == "apk"
    val label = when (ext) {
        "apk" -> "APK"
        "zip" -> "ZIP"
        "deb" -> "DEB"
        "ipa" -> "IPA"
        "json" -> "JSON"
        else -> "FILE"
    }
    val tint = when (ext) {
        "apk" -> MaterialTheme.colorScheme.primary
        "zip" -> MaterialTheme.colorScheme.tertiary
        "deb", "ipa" -> MaterialTheme.colorScheme.secondary
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }
    ElevatedCard(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.Top) {
                Box(
                    modifier = Modifier
                        .size(42.dp)
                        .padding(0.dp),
                    contentAlignment = Alignment.Center
                ) {
                    androidx.compose.material3.Surface(
                        color = tint.copy(alpha = 0.14f),
                        contentColor = tint,
                        shape = RoundedCornerShape(11.dp),
                        modifier = Modifier.size(42.dp)
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Text(label, fontSize = 10.sp, fontWeight = FontWeight.Bold)
                        }
                    }
                }
                Spacer(Modifier.size(11.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = item.name,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                    Spacer(Modifier.height(2.dp))
                    Text(
                        text = item.relativePath,
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    Spacer(Modifier.height(2.dp))
                    Text(
                        text = "${formatBytes(item.size)} · $dateText",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
            Spacer(Modifier.height(10.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                if (isApk) {
                    Button(
                        onClick = onInstall,
                        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)
                    ) {
                        Text("安装", fontSize = 13.sp)
                    }
                }
                OutlinedButton(
                    onClick = onShare,
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)
                ) {
                    Text("分享 / 打开", fontSize = 13.sp)
                }
                Spacer(Modifier.weight(1f))
                TextButton(onClick = onDelete) {
                    Text("删除", fontSize = 13.sp, color = MaterialTheme.colorScheme.error)
                }
            }
        }
    }
}