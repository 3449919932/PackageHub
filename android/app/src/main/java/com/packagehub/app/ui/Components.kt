package com.packagehub.app.ui

import android.content.Intent
import android.net.Uri
import android.provider.Settings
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Person
import androidx.compose.material3.Button
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImagePainter
import coil.compose.SubcomposeAsyncImage
import coil.compose.SubcomposeAsyncImageContent
import coil.request.ImageRequest
import com.packagehub.app.DownloadState
import com.packagehub.app.DownloadStatus
import com.packagehub.app.Repo
import com.packagehub.app.formatBytes
import com.packagehub.app.formatDateOnly
import com.packagehub.app.installApk

@Composable
fun PillBadge(text: String, color: Color) {
    Surface(
        color = color.copy(alpha = 0.14f),
        contentColor = color,
        shape = RoundedCornerShape(999.dp)
    ) {
        Text(
            text = text,
            fontSize = 11.sp,
            fontWeight = FontWeight.Medium,
            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
        )
    }
}

@Composable
fun RepoCard(
    repo: Repo,
    onClick: () -> Unit,
    showOwner: Boolean = false
) {
    ElevatedCard(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = if (showOwner) repo.fullName else repo.name,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 16.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.size(6.dp))
                if (repo.isPrivate) {
                    PillBadge("私有", Color(0xFFD97706))
                } else if (showOwner) {
                    PillBadge("公开", Color(0xFF16A34A))
                }
            }
            if (!repo.description.isNullOrBlank()) {
                Spacer(Modifier.height(6.dp))
                Text(
                    text = repo.description,
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Spacer(Modifier.height(8.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (!repo.language.isNullOrBlank()) {
                    Text(
                        text = repo.language,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.primary,
                        fontWeight = FontWeight.Medium
                    )
                }
                if (repo.updatedAt.isNotBlank()) {
                    Text(
                        text = "更新于 ${formatDateOnly(repo.updatedAt)}",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Spacer(Modifier.weight(1f))
                if (repo.stargazersCount != null) {
                    Text(
                        text = "★ ${repo.stargazersCount}",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }
    }
}

@Composable
fun DownloadControl(
    state: DownloadState?,
    isApk: Boolean,
    onDownload: () -> Unit,
    onRetry: () -> Unit,
    onInstall: (String) -> Unit,
    onShare: (String) -> Unit
) {
    val s = state
    if (s == null) {
        Button(
            onClick = onDownload,
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp)
        ) {
            Text(if (isApk) "下载 APK" else "下载", fontSize = 13.sp)
        }
        return
    }
    when (s.status) {
        DownloadStatus.RUNNING -> {
            Column(modifier = Modifier.fillMaxWidth()) {
                LinearProgressIndicator(
                    progress = { s.progress.coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxWidth()
                )
                Spacer(Modifier.height(4.dp))
                val sizeText = if (s.totalBytes > 0) {
                    "${formatBytes(s.bytesRead)} / ${formatBytes(s.totalBytes)}"
                } else {
                    formatBytes(s.bytesRead)
                }
                val text = if (s.totalBytes > 0) {
                    "下载中 ${(s.progress * 100).toInt().coerceIn(0, 100)}% · $sizeText"
                } else {
                    "下载中 · $sizeText"
                }
                Text(
                    text = text,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
        DownloadStatus.FAILED -> {
            Column {
                Text(
                    text = "失败：${s.message ?: "下载失败"}",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.error
                )
                Spacer(Modifier.height(4.dp))
                Button(
                    onClick = onRetry,
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp)
                ) {
                    Text("重试", fontSize = 13.sp)
                }
            }
        }
        DownloadStatus.DONE -> {
            val path = s.path
            if (path.isNullOrBlank()) {
                Button(
                    onClick = onRetry,
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp)
                ) {
                    Text("重试", fontSize = 13.sp)
                }
            } else {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (isApk) {
                        Button(
                            onClick = { onInstall(path) },
                            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp)
                        ) {
                            Text("安装", fontSize = 13.sp)
                        }
                        OutlinedButton(
                            onClick = { onShare(path) },
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)
                        ) {
                            Text("分享", fontSize = 13.sp)
                        }
                        TextButton(onClick = onRetry) {
                            Text("重下", fontSize = 13.sp)
                        }
                    } else {
                        OutlinedButton(
                            onClick = { onShare(path) },
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)
                        ) {
                            Text("分享 / 打开", fontSize = 13.sp)
                        }
                        TextButton(onClick = onRetry) {
                            Text("重下", fontSize = 13.sp)
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun ProfileAvatar(url: String?, size: Dp) {
    if (url.isNullOrBlank()) {
        AvatarFallback(size)
        return
    }
    SubcomposeAsyncImage(
        model = ImageRequest.Builder(LocalContext.current)
            .data(url)
            .crossfade(true)
            .build(),
        contentDescription = "GitHub 头像",
        contentScale = ContentScale.Crop,
        modifier = Modifier
            .size(size)
            .clip(CircleShape)
    ) {
        if (painter.state is AsyncImagePainter.State.Success) {
            SubcomposeAsyncImageContent()
        } else {
            AvatarFallback(size)
        }
    }
}

@Composable
private fun AvatarFallback(size: Dp) {
    Box(
        modifier = Modifier
            .size(size)
            .clip(CircleShape),
        contentAlignment = Alignment.Center
    ) {
        Surface(
            color = MaterialTheme.colorScheme.primaryContainer,
            modifier = Modifier.size(size)
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = Icons.Default.Person,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(size * 0.55f)
                )
            }
        }
    }
}

@Composable
fun rememberApkInstaller(): (String) -> Unit {
    val context = LocalContext.current
    var pendingInstall by remember { mutableStateOf<String?>(null) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        val path = pendingInstall
        pendingInstall = null
        if (path != null) {
            if (context.packageManager.canRequestPackageInstalls()) {
                installApk(context, path)
            } else {
                Toast.makeText(context, "需要允许「安装未知应用」才能安装", Toast.LENGTH_SHORT).show()
            }
        }
    }
    return { path ->
        if (!context.packageManager.canRequestPackageInstalls()) {
            pendingInstall = path
            try {
                launcher.launch(
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:${context.packageName}")
                    )
                )
            } catch (e: Exception) {
                pendingInstall = null
                Toast.makeText(context, "打不开安装权限设置：${e.message}", Toast.LENGTH_SHORT).show()
            }
        } else {
            installApk(context, path)
        }
    }
}