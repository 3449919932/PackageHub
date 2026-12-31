package com.packagehub.app.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.ClickableText
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.ImageLoader
import coil.decode.SvgDecoder
import coil.request.ImageRequest
import coil.request.SuccessResult
import coil.size.Size
import com.packagehub.app.openUrl
import android.net.Uri
import java.net.URLEncoder

// ==================== Markdown 解析 ====================

enum class ReadmeTableAlignment { Leading, Center, Trailing }

sealed class ReadmeMarkdownBlock {
    data class Heading(val text: String, val level: Int) : ReadmeMarkdownBlock()
    data class Paragraph(val text: String) : ReadmeMarkdownBlock()
    data class Code(val text: String) : ReadmeMarkdownBlock()
    data class Bullet(val level: Int, val text: String) : ReadmeMarkdownBlock()
    data class Numbered(val number: String, val text: String) : ReadmeMarkdownBlock()
    data class Quote(val lines: List<String>) : ReadmeMarkdownBlock()
    data class Table(
        val header: List<String>,
        val rows: List<List<String>>,
        val alignments: List<ReadmeTableAlignment>
    ) : ReadmeMarkdownBlock()

    data class Image(val alt: String, val path: String) : ReadmeMarkdownBlock()
    object Divider : ReadmeMarkdownBlock()
}

object ReadmeMarkdownParser {
    fun parse(raw: String): List<ReadmeMarkdownBlock> {
        val normalized = raw.replace("\r\n", "\n").replace("\r", "\n")
        val lines = preprocessMarkdown(normalized).split("\n")
        val result = ArrayList<ReadmeMarkdownBlock>()
        val paragraph = ArrayList<String>()
        val quoteLines = ArrayList<String>()
        val codeLines = ArrayList<String>()
        var inCode = false

        fun flushParagraph() {
            if (paragraph.isEmpty()) return
            result.add(ReadmeMarkdownBlock.Paragraph(paragraph.joinToString(" ")))
            paragraph.clear()
        }

        fun flushQuote() {
            if (quoteLines.isEmpty()) return
            result.add(ReadmeMarkdownBlock.Quote(quoteLines.toList()))
            quoteLines.clear()
        }

        fun flushCode() {
            if (codeLines.isEmpty() && !inCode) return
            val code = codeLines.joinToString("\n")
            if (code.trim().isNotEmpty()) result.add(ReadmeMarkdownBlock.Code(code))
            codeLines.clear()
        }

        var index = 0
        while (index < lines.size) {
            val line = lines[index]
            val trimmed = line.trim()
            if (!inCode) {
                val table = parseTable(lines, index)
                if (table != null) {
                    flushParagraph()
                    flushQuote()
                    result.add(table.first)
                    index = table.second
                    continue
                }
            }
            index++

            if (trimmed.startsWith("```")) {
                if (inCode) {
                    inCode = false
                    flushCode()
                } else {
                    flushParagraph()
                    flushQuote()
                    inCode = true
                    codeLines.clear()
                }
                continue
            }
            if (inCode) {
                codeLines.add(line)
                continue
            }
            if (trimmed.isEmpty()) {
                flushParagraph()
                flushQuote()
                continue
            }
            if (trimmed.startsWith("#")) {
                val hashes = trimmed.takeWhile { it == '#' }.length
                if (hashes in 1..6) {
                    val content = trimmed.drop(hashes).trim()
                    if (content.isNotEmpty()) {
                        flushParagraph()
                        flushQuote()
                        result.add(ReadmeMarkdownBlock.Heading(content, hashes))
                        continue
                    }
                }
            }
            if (trimmed == "---" || trimmed == "***" || trimmed == "___") {
                flushParagraph()
                flushQuote()
                result.add(ReadmeMarkdownBlock.Divider)
                continue
            }
            if (trimmed.startsWith(">")) {
                flushParagraph()
                quoteLines.add(trimmed.drop(1).trim())
                continue
            }
            val bullet = bulletContent(trimmed)
            if (bullet != null) {
                flushParagraph()
                flushQuote()
                val leading = line.takeWhile { it == ' ' || it == '\t' }.length
                result.add(ReadmeMarkdownBlock.Bullet(minOf(leading / 2, 3), bullet))
                continue
            }
            val numbered = numberedContent(trimmed)
            if (numbered != null) {
                flushParagraph()
                flushQuote()
                result.add(ReadmeMarkdownBlock.Numbered(numbered.first, numbered.second))
                continue
            }
            val image = imageLine(trimmed)
            if (image != null) {
                flushParagraph()
                flushQuote()
                result.add(ReadmeMarkdownBlock.Image(image.first, image.second))
                continue
            }
            val htmlImage = htmlImageSource(trimmed)
            if (htmlImage != null) {
                flushParagraph()
                flushQuote()
                result.add(ReadmeMarkdownBlock.Image("", htmlImage))
                continue
            }

            flushQuote()
            paragraph.add(trimmed)
        }
        flushParagraph()
        flushQuote()
        if (inCode) flushCode()
        return result
    }

    // MARK: 表格

    private fun parseTable(lines: List<String>, start: Int): Pair<ReadmeMarkdownBlock.Table, Int>? {
        if (start + 1 >= lines.size) return null
        val headerLine = lines[start].trim()
        val delimiterLine = lines[start + 1].trim()
        if (!headerLine.contains('|')) return null
        if (!delimiterLine.contains('|') && !delimiterLine.contains('-')) return null
        val headerCells = splitTableRow(headerLine)
        val delimiterCells = splitTableRow(delimiterLine)
        if (headerCells.isEmpty() || delimiterCells.size != headerCells.size) return null
        if (!delimiterCells.all { isTableDelimiter(it) }) return null
        val alignments = delimiterCells.map { tableAlignment(it) }
        val rows = ArrayList<List<String>>()
        var index = start + 2
        while (index < lines.size) {
            val trimmed = lines[index].trim()
            if (trimmed.isEmpty() || !trimmed.contains('|')) break
            if (trimmed.startsWith("```") || trimmed.startsWith("#")) break
            var cells = splitTableRow(trimmed)
            if (cells.isEmpty()) break
            if (cells.size < headerCells.size) {
                cells = cells + List(headerCells.size - cells.size) { "" }
            } else if (cells.size > headerCells.size) {
                cells = cells.take(headerCells.size)
            }
            rows.add(cells)
            index++
        }
        return ReadmeMarkdownBlock.Table(headerCells, rows, alignments) to index
    }

    private fun splitTableRow(line: String): List<String> {
        val trimmed = line.trim()
        val cells = ArrayList<String>()
        val current = StringBuilder()
        var inCode = false
        var escaped = false
        for (ch in trimmed) {
            if (escaped) {
                current.append(ch)
                escaped = false
                continue
            }
            if (ch == '\\') {
                escaped = true
                continue
            }
            if (ch == '`') {
                inCode = !inCode
                current.append(ch)
                continue
            }
            if (ch == '|' && !inCode) {
                cells.add(current.toString().trim())
                current.clear()
                continue
            }
            current.append(ch)
        }
        if (escaped) current.append('\\')
        cells.add(current.toString().trim())
        if (trimmed.startsWith("|") && cells.firstOrNull()?.isEmpty() == true) cells.removeAt(0)
        if (trimmed.endsWith("|") && cells.lastOrNull()?.isEmpty() == true) cells.removeAt(cells.size - 1)
        return cells
    }

    private fun isTableDelimiter(raw: String): Boolean {
        val cell = raw.trim()
        if (cell.isEmpty()) return false
        var dashCount = 0
        for (ch in cell) {
            when (ch) {
                '-' -> dashCount++
                ':' -> Unit
                else -> return false
            }
        }
        return dashCount >= 3
    }

    private fun tableAlignment(raw: String): ReadmeTableAlignment {
        val cell = raw.trim()
        val left = cell.startsWith(":")
        val right = cell.endsWith(":")
        return when {
            left && right -> ReadmeTableAlignment.Center
            right -> ReadmeTableAlignment.Trailing
            else -> ReadmeTableAlignment.Leading
        }
    }

    // MARK: 行内块

    private fun bulletContent(line: String): String? {
        for (prefix in listOf("- ", "* ", "+ ")) {
            if (line.startsWith(prefix)) {
                val content = line.drop(prefix.length).trim()
                return content.ifEmpty { null }
            }
        }
        return null
    }

    private fun numberedContent(line: String): Pair<String, String>? {
        val digits = line.takeWhile { it.isDigit() }
        if (digits.isEmpty() || digits.length == line.length) return null
        val marker = line[digits.length]
        if (marker != '.' && marker != ')') return null
        val after = line.drop(digits.length + 1).trim()
        if (after.isEmpty()) return null
        return digits to after
    }

    private fun imageLine(line: String): Pair<String, String>? {
        if (!line.startsWith("![")) return null
        val sep = line.indexOf("](")
        if (sep < 2) return null
        val alt = line.substring(2, sep)
        val rest = line.substring(sep + 2)
        val close = rest.indexOf(')')
        if (close < 0) return null
        var path = rest.substring(0, close).trim()
        if (path.startsWith("<")) {
            val end = path.indexOf('>')
            if (end > 1) path = path.substring(1, end).trim()
        } else if (path.contains(' ')) {
            path = path.substringBefore(' ').trim()
        }
        if (path.isEmpty()) return null
        return alt to path
    }

    private fun htmlImageSource(line: String): String? {
        val lower = line.lowercase()
        if (!lower.contains("<img")) return null
        for (quote in listOf("\"", "'")) {
            val token = "src=$quote"
            val start = lower.indexOf(token)
            if (start < 0) continue
            val rest = line.substring(start + token.length)
            val end = rest.indexOf(quote)
            if (end >= 0) {
                val src = rest.substring(0, end).trim()
                if (src.isNotEmpty()) return src
            }
        }
        return null
    }

    // MARK: 预处理

    fun preprocessMarkdown(raw: String): String {
        var s = raw
        val codeReplacements = ArrayList<String>()

        fun protectCode(pattern: String) {
            val regex = Regex(pattern)
            s = regex.replace(s) { match ->
                val token = "ZXQMD${codeReplacements.size}QXZ"
                codeReplacements.add(match.value)
                token
            }
        }
        protectCode("```[\\s\\S]*?```")
        protectCode("`[^`\\n]+`")

        // 1) 链接徽章 [![alt](img)](link) -> 直接保留图片
        s = Regex("\\[(!\\[[^\\]]*\\]\\([^)]+\\))\\]\\([^)]+\\)").replace(s) { it.groupValues[1] }
        // 2) 把行内 Markdown 图片拆成独立图片块
        s = Regex("!\\[[^\\]]*\\]\\([^)]+\\)").replace(s) { "\n${it.value}\n" }
        // 3) HTML <img src="..."> -> Markdown 图片
        s = Regex("(?i)<img\\b[^>]*>").replace(s) { match ->
            val tag = match.value
            val src = attributeValue("src", tag).orEmpty()
            if (src.isEmpty()) "" else {
                val alt = attributeValue("alt", tag).orEmpty()
                "\n![$alt]($src)\n"
            }
        }
        // 4) HTML 链接 -> Markdown 链接
        s = Regex("(?is)<a\\b[^>]*href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>").replace(s) { match ->
            val href = match.groupValues[1]
            val label = strippingHTMLTags(match.groupValues[2]).trim()
            if (label.isEmpty()) "" else "[$label]($href)"
        }
        // 4b) HTML 链接包裹的图片同样直接展开
        s = Regex("\\[(!\\[[^\\]]*\\]\\([^)]+\\))\\]\\([^)]+\\)").replace(s) { it.groupValues[1] }
        // 5) HTML 标题
        s = Regex("(?is)<h([1-6])[^>]*>(.*?)</h\\1>").replace(s) { match ->
            val level = match.groupValues[1].toIntOrNull() ?: return@replace match.value
            val title = strippingHTMLTags(match.groupValues[2]).trim()
            "\n${"#".repeat(level)} $title\n"
        }
        // 6) HTML 块/列表/换行 -> Markdown 段落与列表
        s = Regex("(?i)<li\\b[^>]*>").replace(s, "\n- ")
        s = Regex("(?i)<br\\s*/?>").replace(s, "\n")
        s = Regex("(?i)</?(p|div|tr|table|ul|ol|li|blockquote)\\b[^>]*>").replace(s, "\n")
        // 7) 常见行内 HTML 样式 -> Markdown
        s = Regex("(?i)<(strong|b)\\b[^>]*>").replace(s, "**")
        s = Regex("(?i)</(strong|b)>").replace(s, "**")
        s = Regex("(?i)<(em|i)\\b[^>]*>").replace(s, "*")
        s = Regex("(?i)</(em|i)>").replace(s, "*")
        s = Regex("(?i)<code\\b[^>]*>").replace(s, "`")
        s = Regex("(?i)</code>").replace(s, "`")
        // 8) 去掉剩余 HTML 标签并还原常见实体
        s = Regex("<[^>]+>").replace(s, "")
        s = decodeHTMLEntities(s)
        // 9) 压缩过多空行
        s = Regex("\\n{3,}").replace(s, "\n\n")
        // 10) 还原代码块与行内代码
        for (index in codeReplacements.indices.reversed()) {
            s = s.replace("ZXQMD${index}QXZ", codeReplacements[index])
        }
        return s
    }

    private fun attributeValue(name: String, tag: String): String? {
        val regex = Regex("(?i)$name\\s*=\\s*[\"']([^\"']*)[\"']")
        return regex.find(tag)?.groupValues?.getOrNull(1)
    }

    private fun strippingHTMLTags(text: String): String =
        Regex("<[^>]+>").replace(text, "").replace("\n", " ")

    private fun decodeHTMLEntities(text: String): String {
        var result = text
        val map = linkedMapOf(
            "&nbsp;" to " ",
            "&quot;" to "\"",
            "&#39;" to "'",
            "&apos;" to "'",
            "&lt;" to "<",
            "&gt;" to ">",
            "&amp;" to "&"
        )
        for ((key, value) in map) result = result.replace(key, value)
        return result
    }
}

// ==================== 行内样式渲染 ====================

private const val URL_ANNOTATION_TAG = "README_URL"

fun buildReadmeInline(text: String, baseBold: Boolean = false, baseCode: Boolean = false): AnnotatedString =
    buildAnnotatedString {
        appendInline(this, text, baseBold = baseBold, baseCode = baseCode)
    }

private fun appendInline(
    builder: AnnotatedString.Builder,
    text: String,
    baseBold: Boolean = false,
    baseCode: Boolean = false
) {
    var i = 0
    val n = text.length
    while (i < n) {
        val ch = text[i]
        // 行内代码 `code`
        if (ch == '`' && !baseCode) {
            val end = text.indexOf('`', i + 1)
            if (end > i + 1) {
                val code = text.substring(i + 1, end)
                builder.withStyle(
                    SpanStyle(
                        fontFamily = FontFamily.Monospace,
                        fontSize = 13.sp,
                        background = Color(0x22888888)
                    )
                ) { builder.append(code) }
                i = end + 1
                continue
            }
        }
        // 图片语法若残留，显示 alt
        if (ch == '!' && i + 1 < n && text[i + 1] == '[') {
            val sep = text.indexOf("](", i + 2)
            if (sep > 0) {
                val close = text.indexOf(')', sep + 2)
                if (close > sep) {
                    val alt = text.substring(i + 2, sep)
                    if (alt.isNotEmpty()) builder.append(alt)
                    i = close + 1
                    continue
                }
            }
        }
        // 链接 [label](url)
        if (ch == '[') {
            val sep = text.indexOf("](", i + 1)
            if (sep > i) {
                val close = text.indexOf(')', sep + 2)
                if (close > sep + 2) {
                    val label = text.substring(i + 1, sep)
                    val url = text.substring(sep + 2, close).trim()
                    if (label.isNotEmpty() && url.isNotEmpty()) {
                        builder.pushStringAnnotation(URL_ANNOTATION_TAG, url)
                        builder.withStyle(
                            SpanStyle(
                                color = Color(0xFF2563EB),
                                textDecoration = TextDecoration.Underline
                            )
                        ) { appendInline(builder, label, baseBold = baseBold, baseCode = baseCode) }
                        builder.pop()
                    } else {
                        builder.append(label)
                    }
                    i = close + 1
                    continue
                }
            }
        }
        // 加粗 **text** / __text__
        if (!baseBold && ((ch == '*' && i + 1 < n && text[i + 1] == '*') ||
                    (ch == '_' && i + 1 < n && text[i + 1] == '_'))
        ) {
            val marker = text.substring(i, i + 2)
            val end = text.indexOf(marker, i + 2)
            if (end > i + 2) {
                val content = text.substring(i + 2, end)
                builder.withStyle(SpanStyle(fontWeight = FontWeight.Bold)) {
                    appendInline(builder, content, baseBold = true, baseCode = baseCode)
                }
                i = end + 2
                continue
            }
        }
        // 删除线 ~~text~~
        if (ch == '~' && i + 1 < n && text[i + 1] == '~') {
            val end = text.indexOf("~~", i + 2)
            if (end > i + 2) {
                val content = text.substring(i + 2, end)
                builder.withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) {
                    appendInline(builder, content, baseBold = baseBold, baseCode = baseCode)
                }
                i = end + 2
                continue
            }
        }
        // 斜体 *text* / _text_
        if (!baseBold && (ch == '*' || ch == '_')) {
            val end = text.indexOf(ch, i + 1)
            if (end > i + 1 && !text[i + 1].isWhitespace() && !text[end - 1].isWhitespace()) {
                val content = text.substring(i + 1, end)
                builder.withStyle(SpanStyle(fontStyle = FontStyle.Italic)) {
                    appendInline(builder, content, baseBold = baseBold, baseCode = baseCode)
                }
                i = end + 1
                continue
            }
        }
        builder.append(ch)
        i++
    }
}

// ==================== 图片加载 ====================

private object ReadmeImageLoader {
    @Volatile
    private var loader: ImageLoader? = null

    fun get(context: Context): ImageLoader {
        loader?.let { return it }
        synchronized(this) {
            loader?.let { return it }
            val created = ImageLoader.Builder(context.applicationContext)
                .components { add(SvgDecoder.Factory()) }
                .crossfade(false)
                .build()
            loader = created
            return created
        }
    }

    private data class Candidate(val url: String, val headers: Map<String, String> = emptyMap())

    private fun encodedPath(rawPath: String): String =
        rawPath.split("/").filter { it.isNotEmpty() }.joinToString("/") {
            URLEncoder.encode(it, "UTF-8").replace("+", "%20")
        }

    private fun cleanRelativePath(raw: String): String {
        var clean = try {
            Uri.decode(raw)
        } catch (_: Exception) {
            raw
        }
        if (clean.startsWith("//")) return clean
        clean = clean.substringBefore('#').substringBefore('?')
        while (clean.startsWith("./")) clean = clean.removePrefix("./")
        while (clean.startsWith("/")) clean = clean.removePrefix("/")
        val parts = ArrayList<String>()
        for (part in clean.split("/")) {
            when (part) {
                "", "." -> continue
                ".." -> if (parts.isNotEmpty()) parts.removeAt(parts.size - 1)
                else -> parts.add(part)
            }
        }
        return parts.joinToString("/")
    }

    private fun rasterized(raw: String): String? {
        val stripped = raw.removePrefix("https://").removePrefix("http://")
        if (stripped == raw || stripped.isEmpty()) return null
        val encoded = URLEncoder.encode(stripped, "UTF-8").replace("+", "%20")
        return "https://images.weserv.nl/?output=png&url=$encoded"
    }

    private fun shieldsPng(raw: String): String? {
        return try {
            val uri = java.net.URI(raw)
            if (uri.host?.lowercase() != "img.shields.io") return null
            var path = uri.path ?: return null
            path = when {
                path.endsWith(".svg") -> path.dropLast(4) + ".png"
                !path.endsWith(".png") -> "$path.png"
                else -> path
            }
            val query = uri.rawQuery?.let { "?$it" }.orEmpty()
            "https://img.shields.io$path$query"
        } catch (_: Exception) {
            null
        }
    }

    private fun candidates(path: String, owner: String, repoName: String, token: String?): List<Candidate> {
        val list = ArrayList<Candidate>()
        val seen = HashSet<String>()
        fun add(url: String, headers: Map<String, String> = emptyMap()) {
            if (url.isBlank() || !seen.add(url)) return
            list.add(Candidate(url, headers))
        }

        val lower = path.lowercase()
        val isRemote = lower.startsWith("http://") || lower.startsWith("https://") || path.startsWith("//")
        if (isRemote) {
            var url = if (path.startsWith("//")) "https:$path" else path
            if (url.startsWith("http://") && url.contains("github")) url = url.replaceFirst("http://", "https://")
            add(url)
            shieldsPng(url)?.let { add(it) }
            rasterized(url)?.let { add(it) }
            return list
        }

        val clean = cleanRelativePath(path)
        if (clean.isEmpty()) return list
        val encoded = encodedPath(clean)
        val apiUrl = "https://api.github.com/repos/$owner/$repoName/contents/$encoded"
        if (!token.isNullOrBlank()) {
            add(
                apiUrl,
                mapOf(
                    "Authorization" to "Bearer $token",
                    "Accept" to "application/vnd.github.raw+json"
                )
            )
        }
        val jsdelivr = "https://cdn.jsdelivr.net/gh/$owner/$repoName@HEAD/$encoded"
        val raw = "https://raw.githubusercontent.com/$owner/$repoName/HEAD/$encoded"
        add(jsdelivr)
        add(raw)
        rasterized(raw)?.let { add(it) }
        return list
    }

    suspend fun load(
        context: Context,
        path: String,
        owner: String,
        repoName: String,
        token: String?
    ): ImageBitmap? {
        val imageLoader = get(context)
        for (candidate in candidates(path, owner, repoName, token)) {
            val requestBuilder = ImageRequest.Builder(context.applicationContext)
                .data(candidate.url)
                .size(Size.ORIGINAL)
                .addHeader("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36")
                .addHeader("Accept", "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8")
            candidate.headers.forEach { (k, v) -> requestBuilder.addHeader(k, v) }
            val result = try {
                imageLoader.execute(requestBuilder.build())
            } catch (_: Exception) {
                null
            }
            if (result is SuccessResult) {
                val bitmap = drawableToBitmap(result.drawable)
                if (bitmap != null) return bitmap.asImageBitmap()
            }
        }
        return null
    }

    private fun drawableToBitmap(drawable: Drawable): Bitmap? {
        val width = drawable.intrinsicWidth.takeIf { it > 0 } ?: 300
        val height = drawable.intrinsicHeight.takeIf { it > 0 } ?: 120
        val safeWidth = width.coerceIn(1, 2400)
        val safeHeight = height.coerceIn(1, 2400)
        val bitmap = Bitmap.createBitmap(safeWidth, safeHeight, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, canvas.width, canvas.height)
        drawable.draw(canvas)
        return bitmap
    }
}

// ==================== Compose 渲染 ====================

@Composable
fun MarkdownReadmeView(
    text: String,
    owner: String,
    repoName: String,
    token: String?,
    modifier: Modifier = Modifier
) {
    val blocks = remember(text) { ReadmeMarkdownParser.parse(text) }
    val context = LocalContext.current

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        blocks.forEachIndexed { index, block ->
            // 同类块之间不需要额外间距过大，交由各块自身控制
            if (index > 0) {
                val prev = blocks[index - 1]
                if (prev is ReadmeMarkdownBlock.Bullet && block is ReadmeMarkdownBlock.Bullet) {
                    Spacer(Modifier.height(0.dp))
                }
            }
            when (block) {
                is ReadmeMarkdownBlock.Heading -> ReadmeHeadingBlock(block, context)
                is ReadmeMarkdownBlock.Paragraph -> ReadmeInlineText(
                    text = block.text,
                    fontSize = 14.sp,
                    lineHeight = 22.sp,
                    onOpenUrl = { openUrl(context, it) }
                )
                is ReadmeMarkdownBlock.Bullet -> ReadmeListItem(
                    marker = "•",
                    level = block.level,
                    text = block.text,
                    onOpenUrl = { openUrl(context, it) }
                )
                is ReadmeMarkdownBlock.Numbered -> ReadmeListItem(
                    marker = "${block.number}.",
                    level = 0,
                    text = block.text,
                    onOpenUrl = { openUrl(context, it) }
                )
                is ReadmeMarkdownBlock.Code -> ReadmeCodeBlock(block.text)
                is ReadmeMarkdownBlock.Quote -> ReadmeQuoteBlock(block.lines, context)
                is ReadmeMarkdownBlock.Table -> ReadmeTableBlock(block, context)
                is ReadmeMarkdownBlock.Divider -> HorizontalDivider(
                    modifier = Modifier.padding(vertical = 4.dp),
                    color = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f)
                )
                is ReadmeMarkdownBlock.Image -> ReadmeImageBlock(
                    alt = block.alt,
                    path = block.path,
                    owner = owner,
                    repoName = repoName,
                    token = token
                )
            }
        }
    }
}

@Composable
private fun ReadmeHeadingBlock(block: ReadmeMarkdownBlock.Heading, context: Context) {
    val size = when (block.level) {
        1 -> 21.sp
        2 -> 18.sp
        3 -> 16.sp
        else -> 14.5.sp
    }
    Column(modifier = Modifier.fillMaxWidth().padding(top = if (block.level <= 2) 6.dp else 4.dp)) {
        ReadmeInlineText(
            text = block.text,
            fontSize = size,
            lineHeight = size * 1.35f,
            fontWeight = FontWeight.Bold,
            onOpenUrl = { openUrl(context, it) }
        )
        if (block.level <= 2) {
            Spacer(Modifier.height(5.dp))
            HorizontalDivider(
                color = if (block.level == 1) MaterialTheme.colorScheme.primary.copy(alpha = 0.35f)
                else MaterialTheme.colorScheme.outline.copy(alpha = 0.28f)
            )
        }
    }
}

@Composable
private fun ReadmeInlineText(
    text: String,
    fontSize: androidx.compose.ui.unit.TextUnit,
    lineHeight: androidx.compose.ui.unit.TextUnit,
    fontWeight: FontWeight? = null,
    modifier: Modifier = Modifier,
    onOpenUrl: ((String) -> Unit)? = null
) {
    val annotated = remember(text, fontWeight) {
        buildReadmeInline(text, baseBold = fontWeight == FontWeight.Bold)
    }
    val style = TextStyle(
        fontSize = fontSize,
        lineHeight = lineHeight,
        fontWeight = fontWeight,
        color = MaterialTheme.colorScheme.onSurface
    )
    if (onOpenUrl != null) {
        ClickableText(
            text = annotated,
            style = style,
            modifier = modifier.fillMaxWidth(),
            onClick = { offset ->
                annotated.getStringAnnotations(URL_ANNOTATION_TAG, offset, offset)
                    .firstOrNull()?.item?.let(onOpenUrl)
            }
        )
    } else {
        Text(text = annotated, style = style, modifier = modifier)
    }
}

@Composable
private fun ReadmeListItem(
    marker: String,
    level: Int,
    text: String,
    onOpenUrl: (String) -> Unit
) {
    val annotated = remember(text) { buildReadmeInline(text) }
    val style = TextStyle(
        fontSize = 14.sp,
        lineHeight = 22.sp,
        color = MaterialTheme.colorScheme.onSurface
    )
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = (level * 14).dp),
        verticalAlignment = Alignment.Top
    ) {
        Text(
            text = marker,
            style = style,
            fontWeight = if (marker != "•") FontWeight.SemiBold else FontWeight.Normal,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.widthIn(min = 18.dp).padding(end = 6.dp)
        )
        ClickableText(
            text = annotated,
            style = style,
            modifier = Modifier.weight(1f),
            onClick = { offset ->
                annotated.getStringAnnotations(URL_ANNOTATION_TAG, offset, offset)
                    .firstOrNull()?.item?.let(onOpenUrl)
            }
        )
    }
}

@Composable
private fun ReadmeCodeBlock(code: String) {
    Surface(
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f),
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier.fillMaxWidth()
    ) {
        val scroll = rememberScrollState()
        Text(
            text = code,
            fontFamily = FontFamily.Monospace,
            fontSize = 12.sp,
            lineHeight = 18.sp,
            color = MaterialTheme.colorScheme.onSurface,
            modifier = Modifier
                .horizontalScroll(scroll)
                .padding(12.dp)
        )
    }
}

@Composable
private fun ReadmeQuoteBlock(lines: List<String>, context: Context) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(
                MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.35f),
                RoundedCornerShape(10.dp)
            )
    ) {
        Box(
            modifier = Modifier
                .width(4.dp)
                .heightIn(min = 32.dp)
                .background(MaterialTheme.colorScheme.primary, RoundedCornerShape(2.dp))
        )
        Column(
            modifier = Modifier
                .weight(1f)
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            for (line in lines) {
                if (line.isBlank()) {
                    Spacer(Modifier.height(4.dp))
                } else {
                    ReadmeInlineText(
                        text = line,
                        fontSize = 13.5.sp,
                        lineHeight = 21.sp,
                        onOpenUrl = { openUrl(context, it) }
                    )
                }
            }
        }
    }
}

@Composable
private fun ReadmeTableBlock(table: ReadmeMarkdownBlock.Table, context: Context) {
    val columns = table.header.size
    if (columns == 2) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                ReadmeInlineText(
                    text = table.header[0],
                    fontSize = 11.sp,
                    lineHeight = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(0.38f)
                )
                Spacer(Modifier.width(8.dp))
                ReadmeInlineText(
                    text = table.header[1],
                    fontSize = 11.sp,
                    lineHeight = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(0.62f)
                )
            }
            for (row in table.rows) {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.32f),
                    shape = RoundedCornerShape(10.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 9.dp),
                        verticalAlignment = Alignment.Top
                    ) {
                        ReadmeInlineText(
                            text = row.getOrElse(0) { "" },
                            fontSize = 13.sp,
                            lineHeight = 19.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(0.38f)
                        )
                        Spacer(Modifier.width(8.dp))
                        ReadmeInlineText(
                            text = row.getOrElse(1) { "" },
                            fontSize = 13.sp,
                            lineHeight = 19.sp,
                            modifier = Modifier.weight(0.62f)
                        )
                    }
                }
            }
        }
        return
    }

    if (columns <= 1) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            for (row in table.rows) {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.32f),
                    shape = RoundedCornerShape(10.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    ReadmeInlineText(
                        text = row.firstOrNull().orEmpty(),
                        fontSize = 13.sp,
                        lineHeight = 19.sp,
                        modifier = Modifier.padding(10.dp)
                    )
                }
            }
        }
        return
    }

    // 3 列及以上：带表头的可横向滚动网格
    val widths = remember(table) {
        table.header.indices.map { col ->
            val longest = maxOf(
                table.header.getOrNull(col)?.length ?: 0,
                table.rows.maxOfOrNull { it.getOrNull(col)?.length ?: 0 } ?: 0
            )
            (longest * 8 + 30).coerceIn(88, 230).dp
        }
    }
    Surface(
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.25f),
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier.fillMaxWidth().border(
            1.dp,
            MaterialTheme.colorScheme.outline.copy(alpha = 0.25f),
            RoundedCornerShape(12.dp)
        )
    ) {
        Column(modifier = Modifier.horizontalScroll(rememberScrollState())) {
            Row(
                modifier = Modifier
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.5f))
                    .padding(vertical = 9.dp)
            ) {
                table.header.forEachIndexed { i, cell ->
                    Box(modifier = Modifier.width(widths[i]).padding(horizontal = 10.dp)) {
                        ReadmeInlineText(
                            text = cell,
                            fontSize = 12.5.sp,
                            lineHeight = 18.sp,
                            fontWeight = FontWeight.Bold
                        )
                    }
                }
            }
            for (row in table.rows) {
                HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.25f))
                Row(modifier = Modifier.padding(vertical = 9.dp)) {
                    for (i in table.header.indices) {
                        Box(modifier = Modifier.width(widths[i]).padding(horizontal = 10.dp)) {
                            ReadmeInlineText(
                                text = row.getOrNull(i).orEmpty(),
                                fontSize = 12.5.sp,
                                lineHeight = 18.sp
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ReadmeImageBlock(
    alt: String,
    path: String,
    owner: String,
    repoName: String,
    token: String?
) {
    val context = LocalContext.current
    var image by remember(path, owner, repoName) { mutableStateOf<ImageBitmap?>(null) }
    var failed by remember(path, owner, repoName) { mutableStateOf(false) }
    var loading by remember(path, owner, repoName) { mutableStateOf(true) }

    LaunchedEffect(path, owner, repoName, token) {
        loading = true
        failed = false
        val loaded = try {
            ReadmeImageLoader.load(context, path, owner, repoName, token)
        } catch (_: Exception) {
            null
        }
        image = loaded
        failed = loaded == null
        loading = false
    }

    when {
        image != null -> {
            val bmp = image!!
            val ratio = if (bmp.height > 0) bmp.width.toFloat() / bmp.height.toFloat() else 1f
            val isBadge = bmp.height <= 60 || (ratio >= 4f && bmp.height <= 140)
            if (isBadge) {
                Image(
                    bitmap = bmp,
                    contentDescription = alt.ifEmpty { "README 图片" },
                    contentScale = ContentScale.Fit,
                    modifier = Modifier
                        .heightIn(max = 30.dp)
                        .widthIn(max = 280.dp)
                        .aspectRatio(ratio.coerceAtLeast(0.1f))
                )
            } else {
                Image(
                    bitmap = bmp,
                    contentDescription = alt.ifEmpty { "README 图片" },
                    contentScale = ContentScale.Fit,
                    modifier = Modifier
                        .fillMaxWidth()
                        .aspectRatio(ratio.coerceIn(0.2f, 5f))
                )
            }
        }
        loading -> Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(
                    MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.35f),
                    RoundedCornerShape(10.dp)
                )
                .padding(horizontal = 10.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp)
            Spacer(Modifier.width(8.dp))
            Text(
                "正在加载图片…",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        else -> Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(
                    MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.35f),
                    RoundedCornerShape(10.dp)
                )
                .padding(horizontal = 10.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = if (alt.isNotBlank()) "图片未能加载：$alt" else "图片未能加载",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1
            )
        }
    }
}
