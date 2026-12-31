package com.packagehub.app

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/**
 * README 翻译服务：优先使用微软 Edge 翻译公开接口（国内网络通常可直连），
 * 失败时依次回退 Google 翻译和 MyMemory。
 * 翻译前保护代码块、Markdown 链接/图片和 HTML 标签，避免翻译把格式改坏。
 */
object ReadmeTranslationService {
    private const val TOKEN_PREFIX = "ZXQSEG"
    private const val TOKEN_SUFFIX = "QXZ"
    private const val EDGE_ENDPOINT =
        "https://edge.microsoft.com/translate/translatetext?to=zh-Hans&isEnterpriseClient=false"
    private const val USER_AGENT =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/113.0.0.0 Safari/537.36 Edg/113.0.1774.35"

    class TranslateException(message: String) : Exception(message)

    suspend fun translateToSimplifiedChinese(text: String): String = withContext(Dispatchers.IO) {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return@withContext text

        val (protectedText, replacements) = protectStructure(trimmed)
        val chunks = chunkText(protectedText, 1600)

        val translatedParts: List<String> = try {
            translateWithEdgeBatch(chunks)
        } catch (e: Exception) {
            chunks.map { translateChunkWithFallbacks(it) }
        }

        restoreStructure(translatedParts.joinToString("\n"), replacements).trim()
    }

    // MARK: - 格式保护

    /**
     * 把代码块、图片、链接和 HTML 标签替换成不会被翻译的占位符。
     * 嵌套结构（例如 [![徽章](图片)](链接) 或 <img src="URL">）会生成多层占位符，
     * 还原时必须按逆序展开，避免外层先展开后内层占位符残留。
     */
    fun protectStructure(text: String): Pair<String, List<String>> {
        var current = text
        val replacements = ArrayList<String>()
        val patterns = listOf(
            "```[\\s\\S]*?```",
            "`[^`\\n]+`",
            "\\[!\\[[^\\]]*\\]\\([^\\)]+\\)\\]\\([^\\)]+\\)",
            "!\\[[^\\]]*\\]\\([^\\)]+\\)",
            "\\[[^\\]]+\\]\\([^\\)]+\\)",
            "https?://[^\\s)\\]>]+",
            "<[^>]+>"
        )
        for (pattern in patterns) {
            val regex = Regex(pattern)
            val matches = regex.findAll(current).toList()
            if (matches.isEmpty()) continue
            val builder = StringBuilder(current)
            for (match in matches.reversed()) {
                val original = match.value
                val token = "$TOKEN_PREFIX${replacements.size}$TOKEN_SUFFIX"
                replacements.add(original)
                builder.replace(match.range.first, match.range.last + 1, token)
            }
            current = builder.toString()
        }
        return current to replacements
    }

    /** 按逆序展开可正确还原嵌套占位符。 */
    fun restoreStructure(text: String, replacements: List<String>): String {
        var result = text
        for (index in replacements.indices.reversed()) {
            result = result.replace("$TOKEN_PREFIX$index$TOKEN_SUFFIX", replacements[index])
        }
        return result
    }

    private fun chunkText(text: String, limit: Int): List<String> {
        if (text.length <= limit) return listOf(text)
        val chunks = ArrayList<String>()
        var current = StringBuilder()
        for (line in text.split("\n")) {
            if (line.length > limit) {
                if (current.isNotEmpty()) {
                    chunks.add(current.toString())
                    current = StringBuilder()
                }
                var rest = line
                while (rest.length > limit) {
                    chunks.add(rest.substring(0, limit))
                    rest = rest.substring(limit)
                }
                current.append(rest)
                continue
            }
            if (current.length + line.length + 1 > limit && current.isNotEmpty()) {
                chunks.add(current.toString())
                current = StringBuilder(line)
            } else {
                if (current.isNotEmpty()) current.append('\n')
                current.append(line)
            }
        }
        if (current.isNotEmpty()) chunks.add(current.toString())
        return chunks
    }

    // MARK: - 翻译接口（多级回退）

    private fun translateChunkWithFallbacks(chunk: String): String {
        var lastError: Exception? = null
        try {
            val pieces = translateWithEdgeBatch(listOf(chunk))
            val piece = pieces.firstOrNull()?.trim().orEmpty()
            if (piece.isNotEmpty()) return piece
            lastError = TranslateException("翻译服务返回了空结果")
        } catch (e: Exception) {
            lastError = e
        }
        try {
            return translateWithGoogle(chunk)
        } catch (e: Exception) {
            lastError = e
        }
        try {
            val output = StringBuilder()
            for (part in chunkText(chunk, 400)) {
                val piece = translateWithMyMemory(part)
                if (output.isNotEmpty()) output.append('\n')
                output.append(piece)
            }
            if (output.toString().trim().isNotEmpty()) return output.toString()
            lastError = TranslateException("翻译服务返回了空结果")
        } catch (e: Exception) {
            lastError = e
        }
        throw lastError ?: TranslateException("翻译服务请求失败")
    }

    /** 微软 Edge 翻译公开接口，支持一次提交多个文本块，返回顺序与输入一致。 */
    private fun translateWithEdgeBatch(texts: List<String>): List<String> {
        if (texts.isEmpty()) return emptyList()
        val body = JSONArray()
        texts.forEach { body.put(it) }
        val (code, response) = httpRequest(
            method = "POST",
            urlString = EDGE_ENDPOINT,
            body = body.toString().toByteArray(Charsets.UTF_8),
            headers = mapOf("Content-Type" to "application/json")
        )
        if (code !in 200..299) throw TranslateException("微软翻译请求失败（HTTP $code）")
        val rows = JSONArray(response)
        if (rows.length() != texts.size) throw TranslateException("翻译服务返回了空结果")
        val result = ArrayList<String>(texts.size)
        for (i in 0 until rows.length()) {
            val row = rows.optJSONObject(i) ?: throw TranslateException("翻译服务返回了空结果")
            val translations = row.optJSONArray("translations") ?: throw TranslateException("翻译服务返回了空结果")
            val first = translations.optJSONObject(0) ?: throw TranslateException("翻译服务返回了空结果")
            val translated = first.optString("text", "")
            if (translated.trim().isEmpty()) throw TranslateException("翻译服务返回了空结果")
            result.add(translated)
        }
        return result
    }

    private fun translateWithGoogle(text: String): String {
        val form = "q=" + formEncode(text)
        val (code, response) = httpRequest(
            method = "POST",
            urlString = "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=zh-CN&dt=t",
            body = form.toByteArray(Charsets.UTF_8),
            headers = mapOf("Content-Type" to "application/x-www-form-urlencoded; charset=utf-8")
        )
        if (code !in 200..299) throw TranslateException("Google 翻译请求失败（HTTP $code）")
        val json = JSONArray(response)
        val sentences = json.optJSONArray(0) ?: throw TranslateException("翻译服务返回了空结果")
        val output = StringBuilder()
        for (i in 0 until sentences.length()) {
            val row = sentences.optJSONArray(i) ?: continue
            val piece = row.optString(0, "")
            if (piece.isNotEmpty()) output.append(piece)
        }
        if (output.trim().isEmpty()) throw TranslateException("翻译服务返回了空结果")
        return output.toString()
    }

    private fun translateWithMyMemory(text: String): String {
        val url = "https://api.mymemory.translated.net/get?q=${formEncode(text)}&langpair=en%7Czh-CN"
        val (code, response) = httpRequest(method = "GET", urlString = url)
        if (code !in 200..299) {
            if (code == 429) throw TranslateException("备用翻译服务请求过于频繁，请稍后再试")
            throw TranslateException("备用翻译服务请求失败（HTTP $code）")
        }
        val json = JSONObject(response)
        val responseData = json.optJSONObject("responseData")
            ?: throw TranslateException("翻译服务返回了空结果")
        val translated = responseData.optString("translatedText", "")
        if (translated.trim().isEmpty()) throw TranslateException("翻译服务返回了空结果")
        return decodeHTMLEntities(translated)
    }

    private fun httpRequest(
        method: String,
        urlString: String,
        body: ByteArray? = null,
        headers: Map<String, String> = emptyMap()
    ): Pair<Int, String> {
        val conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 15_000
            readTimeout = 30_000
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", USER_AGENT)
            setRequestProperty("Accept", "application/json, text/plain, */*")
            headers.forEach { (k, v) -> setRequestProperty(k, v) }
            if (body != null) {
                doOutput = true
                setFixedLengthStreamingMode(body.size)
                outputStream.use { it.write(body) }
            }
        }
        return try {
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.use { input ->
                BufferedReader(InputStreamReader(input, Charsets.UTF_8)).readText()
            }.orEmpty()
            code to text
        } finally {
            conn.disconnect()
        }
    }

    private fun formEncode(text: String): String =
        URLEncoder.encode(text, "UTF-8").replace("+", "%20")

    private fun decodeHTMLEntities(text: String): String {
        var result = text
        val map = linkedMapOf(
            "&quot;" to "\"",
            "&#39;" to "'",
            "&amp;" to "&",
            "&lt;" to "<",
            "&gt;" to ">",
            "&nbsp;" to " "
        )
        for ((k, v) in map) result = result.replace(k, v)
        return result
    }
}
