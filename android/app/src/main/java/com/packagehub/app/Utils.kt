package com.packagehub.app

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.widget.Toast
import androidx.core.content.FileProvider
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

fun formatBytes(bytes: Long): String {
    if (bytes < 0) return "未知大小"
    if (bytes < 1024) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024) return String.format(Locale.US, "%.1f KB", kb)
    val mb = kb / 1024.0
    if (mb < 1024) return String.format(Locale.US, "%.2f MB", mb)
    return String.format(Locale.US, "%.2f GB", mb / 1024.0)
}

fun formatDateOnly(iso: String?): String {
    if (iso.isNullOrBlank()) return ""
    return if (iso.length >= 10) iso.substring(0, 10) else iso
}

fun formatResetTime(epochSeconds: Long): String {
    return SimpleDateFormat("MM-dd HH:mm", Locale.getDefault()).format(Date(epochSeconds * 1000))
}

fun safeFileName(name: String): String {
    val base = name.substringAfterLast('/').substringAfterLast('\\')
    val cleaned = base.replace(Regex("""[\\/:*?"<>|]"""), "_").trim()
    return cleaned.ifBlank { "download.bin" }
}

fun normalizeBaseUrl(url: String): String {
    var s = url.trim()
    while (s.endsWith("/")) s = s.dropLast(1)
    return s
}

fun downloadsRoot(context: Context): File {
    val dir = File(context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: context.filesDir, "PackageHub")
    if (!dir.exists()) dir.mkdirs()
    return dir
}

fun openUrl(context: Context, url: String) {
    try {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    } catch (e: Exception) {
        Toast.makeText(context, "打不开链接：${e.message}", Toast.LENGTH_SHORT).show()
    }
}

fun mimeForFile(name: String): String {
    return when (assetKind(name)) {
        AssetKind.APK -> "application/vnd.android.package-archive"
        AssetKind.DEB -> "application/vnd.debian.binary-package"
        AssetKind.IPA -> "application/octet-stream"
        AssetKind.OTHER -> when {
            name.endsWith(".zip", true) -> "application/zip"
            name.endsWith(".txt", true) || name.endsWith(".log", true) -> "text/plain"
            else -> "*/*"
        }
    }
}

fun installApk(context: Context, path: String) {
    try {
        val file = File(path)
        if (!file.exists()) {
            Toast.makeText(context, "安装包不存在，请重新下载", Toast.LENGTH_SHORT).show()
            return
        }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(intent)
    } catch (e: Exception) {
        Toast.makeText(context, "拉起安装失败：${e.message}", Toast.LENGTH_SHORT).show()
    }
}

fun shareFile(context: Context, path: String, fileName: String) {
    try {
        val file = File(path)
        if (!file.exists()) {
            Toast.makeText(context, "文件不存在", Toast.LENGTH_SHORT).show()
            return
        }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = mimeForFile(fileName)
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(intent, "分享 / 发送到"))
    } catch (e: Exception) {
        Toast.makeText(context, "分享失败：${e.message}", Toast.LENGTH_SHORT).show()
    }
}