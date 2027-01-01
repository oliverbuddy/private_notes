package com.xiaoji.xiaoji

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.DocumentsContract
import io.flutter.plugin.common.MethodChannel
import java.io.DataInputStream
import java.io.File
import java.security.SecureRandom
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/**
 * 备份相关的原生实现：流式压缩 / 解压 / 系统「另存为」。
 *
 * 全部走文件流，Dart 侧只传路径 —— 图多、笔记多的用户导出时不会因为
 * 把整个 zip 读成字节数组而 OOM。
 */
internal class BackupBridge(private val activity: Activity) {

    private var pendingResult: MethodChannel.Result? = null
    private var pendingSource: String? = null
    private var pendingTree: MethodChannel.Result? = null

    companion object {
        private const val REQUEST_SAVE = 4101
        private const val REQUEST_TREE = 4103
        private const val MIME_ZIP = "application/zip"

        /** 明文 zip 与口令加密包的分界标记，Dart 侧读前 6 字节判断。 */
        private const val ENC_MAGIC = "XJENC1"
        private const val ENC_SALT_BYTES = 16
        private const val ENC_IV_BYTES = 12
        private const val GCM_TAG_BITS = 128
        private const val PBKDF2_ITERATIONS = 150_000
        private const val KEY_BITS = 256

        /** manifest.json 读取上限：摘要文件只是几十字节，超限视为异常包。 */
        private const val MAX_MANIFEST_BYTES = 64 * 1024

        /** 与 Dart 侧一致：这些目录不参与备份，恢复时也会跳过。 */
        private val EXCLUDED_ARCHIVE_DIRS =
            listOf("backups", "trash", "tmp", "versions", "index")

        /**
         * 恢复时会被跳过的条目：统计摘要时必须用同一套口径，
         * 否则旧包会出现「提示 22 篇、实际只恢复 8 篇」的错位。
         */
        private fun isExcludedArchivePath(path: String): Boolean {
            if (path.split('/').first().startsWith("export-")) return true
            return EXCLUDED_ARCHIVE_DIRS.any {
                path == it || path.startsWith("$it/")
            }
        }
    }

    // -------------------------------------------------------------------------
    // 后台执行
    // -------------------------------------------------------------------------

    /**
     * 备份/恢复的整包读写（压缩、解压、加解密、外置目录写入）都在这个
     * 单线程队列里执行：笔记里的附件多、体积大时，压缩要几十秒甚至更久，
     * 放在主线程会卡死界面甚至触发 ANR。
     *
     * 单线程同时保证同一个备份任务的各步骤不会互相插队。
     */
    private val worker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * 把 [task] 丢到后台线程执行，结果切回主线程再回复。
     *
     * MethodChannel 要求 `result.success/error` 在平台线程调用，
     * 这里包一层代理：后台线程只操作代理，代理负责 post 回主线程。
     */
    fun runInBackground(
        result: MethodChannel.Result,
        task: (MethodChannel.Result) -> Unit,
    ) {
        val reply = object : MethodChannel.Result {
            override fun success(value: Any?) {
                mainHandler.post { result.success(value) }
            }

            override fun error(code: String, message: String?, details: Any?) {
                mainHandler.post { result.error(code, message, details) }
            }

            override fun notImplemented() {
                mainHandler.post { result.notImplemented() }
            }
        }
        worker.execute {
            try {
                task(reply)
            } catch (e: Exception) {
                // 兜底：任务里没接住的异常也要给 Dart 一个明确结果，
                // 不能让「立即备份」一直停在加载态。
                reply.error("native_failed", e.message ?: "原生处理失败", null)
            }
        }
    }

    // -------------------------------------------------------------------------
    // 外置备份目录（SAF）
    // -------------------------------------------------------------------------

    /** 让用户选一个文件夹作为外置备份位置；授权会持久化，重启后仍可写入。 */
    fun pickDirectory(result: MethodChannel.Result) {
        if (pendingTree != null) {
            result.error("busy", "正在等待上一次选择", null)
            return
        }
        pendingTree = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
            )
        }
        try {
            activity.startActivityForResult(intent, REQUEST_TREE)
        } catch (e: Exception) {
            pendingTree = null
            result.error("no_picker", e.message ?: "无法打开文件夹选择器", null)
        }
    }

    /**
     * 把 [sourcePath] 写入用户选定的目录，并按前缀保留最近 [keep] 份。
     *
     * 走 DocumentsContract 而不是第三方库：只要一个 ZIP 的落盘 + 列表清理，
     * 用系统 API 就够，也不必处理存储权限。
     */
    fun writeToTree(
        treeUri: String,
        sourcePath: String,
        fileName: String,
        keepPrefix: String,
        keep: Int,
        result: MethodChannel.Result,
    ) {
        try {
            val tree = Uri.parse(treeUri)
            val resolver = activity.contentResolver
            val treeDocId = DocumentsContract.getTreeDocumentId(tree)
            val parent = DocumentsContract.buildDocumentUriUsingTree(tree, treeDocId)
            // 加密包不是 zip：部分文件管理器/网盘会按 MIME 给文件名补 .zip，
            // 导致轮换和用户辨认都出错，这里与「另存为」保持一致用二进制流。
            val mime = if (fileName.endsWith(".xiaoji")) {
                "application/octet-stream"
            } else {
                MIME_ZIP
            }
            val created = DocumentsContract.createDocument(
                resolver,
                parent,
                mime,
                fileName,
            ) ?: throw IllegalStateException("无法在所选文件夹里创建文件")

            try {
                File(sourcePath).inputStream().buffered().use { input ->
                    resolver.openOutputStream(created)?.use { output ->
                        input.copyTo(output)
                    } ?: throw IllegalStateException("无法写入所选文件夹")
                }
            } catch (e: Exception) {
                // 半截备份也会参与「只保留最近 N 份」的轮换，把好备份挤掉；
                // 写入失败必须立刻删掉它。
                try {
                    DocumentsContract.deleteDocument(resolver, created)
                } catch (_: Exception) {
                    // 删不掉时由下一轮备份继续覆盖/清理，至少不再当作有效备份。
                }
                throw e
            }

            try {
                pruneTree(tree, keepPrefix, keep, created)
            } catch (_: Exception) {
                // 清理旧备份失败不能让已写入的新备份被当成失败。
            }

            result.success(created.toString())
        } catch (e: Exception) {
            result.error("tree_write_failed", e.message ?: "写入外置备份失败", null)
        }
    }

    /** 删除同前缀的旧备份，只保留最新 [keep] 份（含刚写入的那份）。 */
    private fun pruneTree(tree: Uri, prefix: String, keep: Int, keepUri: Uri) {
        if (keep <= 0) {
            return
        }
        val resolver = activity.contentResolver
        val treeDocId = DocumentsContract.getTreeDocumentId(tree)
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, treeDocId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        )
        val items = mutableListOf<Triple<String, String, Long>>()
        resolver.query(children, projection, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.getString(0) ?: continue
                val name = cursor.getString(1) ?: continue
                val modified = if (cursor.isNull(2)) 0L else cursor.getLong(2)
                if (name.startsWith(prefix) &&
                    // 手动「导出」的文件也可能存进同一个文件夹（xiaoji-export-*），
                    // 不能被自动备份的轮换误删。
                    !name.startsWith("xiaoji-export-") &&
                    (name.endsWith(".zip") || name.endsWith(".xiaoji"))
                ) {
                    items.add(Triple(id, name, modified))
                }
            }
        }
        val keepDocId = DocumentsContract.getDocumentId(keepUri)
        // 刚写入的这份单独排除，其余按时间倒序只保留 keep - 1 份。
        // 不能依赖「新文件时间戳一定最大」：部分 provider 返回 0 或旧时间，
        // 会把它排到后面，连带把本该保留的旧备份一起删掉。
        val others = items
            .filter { it.first != keepDocId }
            .sortedByDescending { it.third }
        for (index in maxOf(0, keep - 1) until others.size) {
            val id = others[index].first
            try {
                DocumentsContract.deleteDocument(
                    resolver,
                    DocumentsContract.buildDocumentUriUsingTree(tree, id),
                )
            } catch (_: Exception) {
                // 某个文件删不掉（只读目录 / 被占用）不影响备份结果。
            }
        }
    }

    /** 这些格式本身已经是压缩态，再 deflate 只会白烧 CPU（体积几乎不变）。 */
    private val STORED_EXTENSIONS = setOf(
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif",
        "mp4", "mov", "m4v", "mkv", "avi", "webm",
        "mp3", "m4a", "aac", "ogg", "opus", "flac",
        "zip", "gz", "xz", "7z", "rar",
    )

    /**
     * 写一个 zip 条目：已压缩的多媒体直接 STORED，其余正常 deflate。
     *
     * STORED 必须提前给出大小和 CRC，所以先流式扫一遍文件（只算 CRC，
     * 比 deflate 快得多）。附件导入后不再修改，不存在两遍内容不一致。
     */
    private fun writeZipEntry(zip: ZipOutputStream, entryName: String, payload: File) {
        val entry = ZipEntry(entryName)
        if (payload.extension.lowercase() in STORED_EXTENSIONS) {
            val crc = CRC32()
            var size = 0L
            val buffer = ByteArray(64 * 1024)
            payload.inputStream().buffered().use { input ->
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    crc.update(buffer, 0, read)
                    size += read
                }
            }
            entry.method = ZipEntry.STORED
            entry.size = size
            entry.compressedSize = size
            entry.crc = crc.value
        }
        zip.putNextEntry(entry)
        payload.inputStream().buffered().use { it.copyTo(zip) }
        zip.closeEntry()
    }

    /** 把 [sourceRoot] 下的文件打成 zip 写到 [targetPath]。 */
    fun zipTree(
        sourceRoot: String,
        targetPath: String,
        excludePaths: List<String>?,
        overrides: Map<String, String>?,
        result: MethodChannel.Result,
    ) {
        try {
            val source = File(sourceRoot)
            if (!source.exists()) {
                result.error("missing_source", "笔记目录不存在", null)
                return
            }
            val excludes = excludePaths ?: emptyList()
            val overrideMap = overrides ?: emptyMap()
            val target = File(targetPath)
            target.parentFile?.mkdirs()
            val emitted = HashSet<String>()
            ZipOutputStream(target.outputStream().buffered()).use { zip ->
                source.walkTopDown()
                    .onEnter { it == source || it.name != "tmp" }
                    .filter { it.isFile && !it.name.endsWith(".tmp") }
                    .forEach { file ->
                        val entryName = file.relativeTo(source).invariantSeparatorsPath
                        // 默认排除锁定笔记：路径完全匹配，或落在被排除的目录下。
                        if (excludes.any {
                                entryName == it || entryName.startsWith("$it/")
                            }
                        ) {
                            return@forEach
                        }
                        val payload = overrideMap[entryName]?.let { File(it) } ?: file
                        writeZipEntry(zip, entryName, payload)
                        emitted.add(entryName)
                    }
                // overrides 里还有源目录不存在的条目（manifest.json 就是这种）：
                // 它们不是「替换」，而是「额外写入」，必须单独补一遍，
                // 否则备份包永远拿不到摘要。
                overrideMap.forEach { (entryName, sourcePath) ->
                    if (entryName in emitted) {
                        return@forEach
                    }
                    if (excludes.any {
                            entryName == it || entryName.startsWith("$it/")
                        }
                    ) {
                        return@forEach
                    }
                    val payload = File(sourcePath)
                    if (!payload.exists()) {
                        return@forEach
                    }
                    writeZipEntry(zip, entryName, payload)
                    emitted.add(entryName)
                }
            }
            result.success(target.absolutePath)
        } catch (e: Exception) {
            result.error("zip_failed", e.message ?: "压缩失败", null)
        }
    }

    /**
     * 读取备份包摘要，不解压任何内容。
     *
     * 优先取包内 `manifest.json`；旧包没有 manifest 时用条目名扫描出
     * 笔记数 / 附件数，恢复前仍能给出可核对的信息。
     */
    fun inspectZip(zipPath: String, result: MethodChannel.Result) {
        try {
            val zip = File(zipPath)
            if (!zip.exists()) {
                result.error("missing_zip", "备份文件不存在", null)
                return
            }
            var manifest: String? = null
            var notes = 0
            var assets = 0
            // 只读中央目录和清单，打开确认弹层时不解压大附件。
            ZipFile(zip).use { archive ->
                for (entry in archive.entries()) {
                    val name = entry.name.replace('\\', '/')
                    if (entry.isDirectory || name.endsWith(".tmp") ||
                        name.contains("..") || isExcludedArchivePath(name)
                    ) continue
                    when {
                        name == "manifest.json" ->
                            manifest = archive.getInputStream(entry).use { readManifest(it) }
                        name.startsWith("assets/") -> assets++
                        name.endsWith(".md", ignoreCase = true) -> notes++
                    }
                }
            }
            result.success(
                mapOf(
                    "manifest" to manifest,
                    "noteCount" to notes,
                    "assetCount" to assets,
                ),
            )
        } catch (e: Exception) {
            result.error("inspect_failed", e.message ?: "读取备份信息失败", null)
        }
    }

    /** 限量读取 manifest.json；超过 [MAX_MANIFEST_BYTES] 返回 null。 */
    private fun readManifest(input: java.io.InputStream): String? {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(4096)
        while (true) {
            val read = input.read(buffer)
            if (read < 0) break
            if (out.size() + read > MAX_MANIFEST_BYTES) {
                return null
            }
            out.write(buffer, 0, read)
        }
        return out.toByteArray().toString(Charsets.UTF_8)
    }

    // -------------------------------------------------------------------------
    // 口令加密（导出 / 外置备份）
    // -------------------------------------------------------------------------

    /**
     * 用口令加密整份备份文件。
     *
     * 格式：`XJENC1` + 16 字节盐 + 12 字节 IV + AES-256-GCM 密文（含认证标签）。
     * 密钥由 PBKDF2-HMAC-SHA1 派生 —— 选 SHA1 是为了 API 24 也能解，
     * 换机恢复不会因为新旧系统不同而打不开。
     */
    fun encryptFile(
        sourcePath: String,
        targetPath: String,
        password: String,
        result: MethodChannel.Result,
    ) {
        try {
            val source = File(sourcePath)
            if (!source.exists()) {
                result.error("missing_source", "待加密的备份不存在", null)
                return
            }
            if (password.length < 6) {
                result.error("weak_password", "备份口令至少 6 位", null)
                return
            }
            val salt = ByteArray(ENC_SALT_BYTES).also { SecureRandom().nextBytes(it) }
            val iv = ByteArray(ENC_IV_BYTES).also { SecureRandom().nextBytes(it) }
            val key = deriveKey(password, salt)
            val target = File(targetPath)
            target.parentFile?.mkdirs()
            try {
                target.outputStream().buffered().use { output ->
                    output.write(ENC_MAGIC.toByteArray(Charsets.US_ASCII))
                    output.write(salt)
                    output.write(iv)
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(
                        Cipher.ENCRYPT_MODE,
                        key,
                        GCMParameterSpec(GCM_TAG_BITS, iv),
                    )
                    // 手动 update + doFinal 而不是 CipherOutputStream：
                    // 中途失败时不会吞掉 doFinal 的异常，也能明确删掉半截密文。
                    source.inputStream().buffered().use { input ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            val out = cipher.update(buffer, 0, read)
                            if (out != null && out.isNotEmpty()) output.write(out)
                        }
                        val tail = cipher.doFinal()
                        if (tail.isNotEmpty()) output.write(tail)
                    }
                }
            } catch (e: Exception) {
                try {
                    if (target.exists()) target.delete()
                } catch (_: Exception) {
                    // 删不掉的半截文件由 Dart 侧清理临时目录兜底。
                }
                throw e
            }
            result.success(target.absolutePath)
        } catch (e: Exception) {
            result.error("encrypt_failed", e.message ?: "加密失败", null)
        }
    }

    /** 解密 [encryptFile] 生成的文件；口令不对时返回 `bad_password`。 */
    fun decryptFile(
        sourcePath: String,
        targetPath: String,
        password: String,
        result: MethodChannel.Result,
    ) {
        val target = File(targetPath)
        try {
            val source = File(sourcePath)
            if (!source.exists()) {
                result.error("missing_source", "备份文件不存在", null)
                return
            }
            DataInputStream(source.inputStream().buffered()).use { data ->
                val magic = ByteArray(ENC_MAGIC.length)
                data.readFully(magic)
                if (String(magic, Charsets.US_ASCII) != ENC_MAGIC) {
                    result.error("not_encrypted", "不是加密备份文件", null)
                    return
                }
                val salt = ByteArray(ENC_SALT_BYTES)
                data.readFully(salt)
                val iv = ByteArray(ENC_IV_BYTES)
                data.readFully(iv)
                val key = deriveKey(password, salt)
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(
                    Cipher.DECRYPT_MODE,
                    key,
                    GCMParameterSpec(GCM_TAG_BITS, iv),
                )
                target.parentFile?.mkdirs()
                try {
                    target.outputStream().buffered().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = data.read(buffer)
                            if (read < 0) break
                            val out = cipher.update(buffer, 0, read)
                            if (out != null && out.isNotEmpty()) output.write(out)
                        }
                        // 认证标签只在 doFinal 校验：不能用 CipherInputStream，
                        // 旧 Android 上它会吞掉 AEADBadTagException，把未认证的
                        // 截断明文当成功返回。这里标签不符必然抛异常并删目标文件。
                        val tail = cipher.doFinal()
                        if (tail.isNotEmpty()) output.write(tail)
                    }
                } catch (e: Exception) {
                    try {
                        if (target.exists()) target.delete()
                    } catch (_: Exception) {
                        // 半截明文删不掉也不能留在临时目录里被误用，交由 cleanTempDir 兜底。
                    }
                    throw e
                }
            }
            result.success(target.absolutePath)
        } catch (e: Exception) {
            // GCM 认证失败（包括 AEADBadTagException）统一口径，
            // 不把底层异常名暴露给用户。
            try {
                if (target.exists()) {
                    target.delete()
                }
            } catch (_: Exception) {
                // 同上：清理兜底。
            }
            result.error("bad_password", "口令不正确或文件已损坏", null)
        }
    }

    private fun deriveKey(password: String, salt: ByteArray): SecretKey {
        val spec = PBEKeySpec(password.toCharArray(), salt, PBKDF2_ITERATIONS, KEY_BITS)
        try {
            val factory = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA1")
            return SecretKeySpec(factory.generateSecret(spec).encoded, "AES")
        } finally {
            spec.clearPassword()
        }
    }

    /**
     * zip 条目名是否安全：拒绝空名、绝对路径、盘符和任何 `..`。
     *
     * 旧实现只判 `contains("..")`，`/data/...` 这种绝对条目会被
     * `File(dest, name)` 解析成 dest 之外的真实路径。
     */
    private fun isSafeZipEntryName(name: String): Boolean {
        if (name.isEmpty() || name.startsWith("/") || name.contains("..")) {
            return false
        }
        if (name.length >= 2 && name[1] == ':') {
            return false
        }
        return true
    }

    /** 把 [zipPath] 解压到 [destDir]（拒绝 `..` 与绝对路径越目录）。 */
    fun unzipTo(zipPath: String, destDir: String, result: MethodChannel.Result) {
        try {
            val zip = File(zipPath)
            if (!zip.exists()) {
                result.error("missing_zip", "备份文件不存在", null)
                return
            }
            // 先按中央目录完整解析一遍：被截断 / 半截下载的包会在这里直接
            // 抛异常，而不是被 ZipInputStream 悄悄只解出一部分条目后继续
            // 恢复（那样会把未出现的附件当成「备份里没有」清掉）。
            //
            // 同时累加解压后的总体积：恢复要先解压到临时目录，再合并进
            // Xiaoji/，峰值约等于 2 倍。大附件备份就有几百 MB，不预检很
            // 容易解到一半空间耗尽，留下一个半残的恢复现场。
            var expandedBytes = 0L
            try {
                ZipFile(zip).use { archive ->
                    archive.entries().asSequence().forEach { entry ->
                        val name = entry.name.replace('\\', '/')
                        if (!entry.isDirectory &&
                            isSafeZipEntryName(name) &&
                            !isExcludedArchivePath(name) &&
                            !name.endsWith(".tmp") &&
                            entry.size > 0
                        ) {
                            expandedBytes += entry.size
                        }
                    }
                }
            } catch (e: Exception) {
                result.error("invalid_zip", "备份文件不完整或已损坏", null)
                return
            }
            val dest = File(destDir)
            dest.mkdirs()
            val destCanonical = dest.canonicalFile
            // 预留 64 MB 余量给解压过程中的临时文件与缓存，避免刚好卡在
            // 临界值上把系统空间彻底吃满。
            val required = expandedBytes * 2 + 64L * 1024 * 1024
            val available = try {
                StatFs(dest.path).availableBytes
            } catch (_: Exception) {
                -1L
            }
            if (available in 0 until required) {
                val needMb = required / (1024 * 1024)
                val freeMb = available / (1024 * 1024)
                result.error(
                    "no_space",
                    "剩余空间不足：恢复约需 ${needMb}MB，当前可用 ${freeMb}MB",
                    null,
                )
                return
            }
            ZipInputStream(zip.inputStream().buffered()).use { input ->
                var entry: ZipEntry? = input.nextEntry
                while (entry != null) {
                    val name = entry.name.replace('\\', '/')
                    if (!isSafeZipEntryName(name) ||
                        isExcludedArchivePath(name) ||
                        name.endsWith(".tmp")
                    ) {
                        // 越界/绝对路径/排除目录一律跳过，不落任何内容。
                        entry = input.nextEntry
                        continue
                    }
                    val target = File(dest, name).canonicalFile
                    // canonical 兜底：解析后必须仍在 dest 目录之内，防止
                    // 符号链接或 ../ 变体写到应用其它目录。
                    if (target != destCanonical &&
                        !target.path.startsWith(destCanonical.path + File.separator)
                    ) {
                        entry = input.nextEntry
                        continue
                    }
                    if (entry.isDirectory) {
                        target.mkdirs()
                    } else {
                        target.parentFile?.mkdirs()
                        target.outputStream().buffered().use { output ->
                            input.copyTo(output)
                        }
                    }
                    input.closeEntry()
                    entry = input.nextEntry
                }
            }
            result.success(dest.absolutePath)
        } catch (e: Exception) {
            result.error("unzip_failed", e.message ?: "解压失败", null)
        }
    }

    /**
     * 拉起系统「另存为」，把 [sourcePath] 流式复制到用户选的位置。
     *
     * 用 ACTION_CREATE_DOCUMENT 而不是插件：插件要求把文件字节交给 Dart
     * 再回传，大文件一样会 OOM。这里只传 URI，复制在原生侧完成。
     */
    fun saveFileToUser(
        sourcePath: String,
        fileName: String,
        mimeType: String,
        result: MethodChannel.Result,
    ) {
        val source = File(sourcePath)
        if (!source.exists()) {
            result.error("missing_source", "临时文件不存在", null)
            return
        }
        pendingResult = result
        pendingSource = sourcePath
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            // 加密包不是 zip（扩展名 .xiaoji），用通用二进制类型，
            // 避免系统文件管理器把它当压缩包打开。
            type = mimeType.ifBlank { MIME_ZIP }
            putExtra(Intent.EXTRA_TITLE, fileName)
        }
        try {
            activity.startActivityForResult(intent, REQUEST_SAVE)
        } catch (e: Exception) {
            pendingResult = null
            pendingSource = null
            result.error("no_picker", e.message ?: "无法打开保存对话框", null)
        }
    }

    /** 供 Activity 的 onActivityResult 调用；返回 true 表示本次结果已处理。 */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQUEST_TREE) {
            val result = pendingTree
            pendingTree = null
            if (result == null) {
                return true
            }
            val uri: Uri? = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null) {
                // 用户取消：Dart 侧按 null 处理。
                result.success(null)
                return true
            }
            try {
                activity.contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
            } catch (e: Exception) {
                // 个别 ROM 不允许持久化：本次授权仍然可用，只是重启后要重选。
            }
            result.success(uri.toString())
            return true
        }
        if (requestCode != REQUEST_SAVE) {
            return false
        }
        val result = pendingResult
        val source = pendingSource
        pendingResult = null
        pendingSource = null
        if (result == null) {
            return true
        }
        val uri: Uri? = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            // 用户取消：Dart 侧按 null 处理，静默返回。
            result.success(null)
            return true
        }
        // 大备份文件（含附件）复制到用户选的位置同样可能上百 MB，
        // 放到后台线程，避免「另存为」确定后界面卡住。
        val src = File(source ?: "")
        runInBackground(result) { reply ->
            try {
                activity.contentResolver.openOutputStream(uri)?.use { output ->
                    src.inputStream().buffered().use { it.copyTo(output) }
                } ?: throw IllegalStateException("无法写入所选位置")
                reply.success(uri.toString())
            } catch (e: Exception) {
                reply.error("copy_failed", e.message ?: "写入失败", null)
            }
        }
        return true
    }
}
