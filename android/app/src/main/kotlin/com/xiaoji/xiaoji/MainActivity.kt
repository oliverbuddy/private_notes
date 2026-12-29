package com.xiaoji.xiaoji

import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.res.Configuration
import android.app.UiModeManager
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import org.json.JSONObject

/**
 * 原生桥接：
 *  1. 「长按图标 → 新建小记」快捷方式动作（xiaoji/shortcuts）；
 *  2. 系统动作：图片保存到相册、打开外部链接（xiaoji/native）。
 */
class MainActivity : FlutterActivity() {

    private var pendingAction: String? = null
    private var channel: MethodChannel? = null

    /**
     * 其他 App 分享进来的内容，等 Dart 侧取走：
     * `{text, items:[{kind,path,name}], skipped}`。
     */
    private var pendingShare: Map<String, Any?>? = null

    /** 其他 App「用其他应用打开」送进来的 Markdown：{name, text}，等 Dart 取走。 */
    private var pendingOpenMarkdown: Map<String, Any?>? = null

    /** 其他 App「用其他应用打开」送进来的 PDF：{name, path}（已拷到缓存），等 Dart 取走。 */
    private var pendingOpenFile: Map<String, Any?>? = null

    private lateinit var backupBridge: BackupBridge
    private lateinit var securityBridge: SecurityBridge

    override fun onCreate(savedInstanceState: Bundle?) {
        // 必须在 super.onCreate 之前读，super 之后 intent 可能已被引擎消费。
        pendingAction = intent?.getStringExtra(EXTRA_ACTION)
        super.onCreate(savedInstanceState)
        // 启动窗口底色按 settings.json 的主题/密度设置，而不是只跟随系统
        // uiMode：App 主题与系统相反时，冷启动也不会先闪一下另一种底色。
        applyWindowBackgroundFromSettings()
        handleShareIntent(intent)
        handleOpenDocumentIntent(intent)
        // 手势导航：页面已铺到系统栏后面，但导航栏底色默认是主题黑，
        // 底部会露出一条黑边。这里把导航栏背景设为透明，让页面底色透上来；
        // 同时关掉系统给导航栏加的对比度遮罩（否则仍是半透明灰条）。
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "consumeInitialAction" -> {
                    result.success(pendingAction)
                    pendingAction = null
                }
                else -> result.notImplemented()
            }
        }
        // 系统动作独立通道：相册写入、打开外部链接，与启动快捷方式无关。
        backupBridge = BackupBridge(this)
        securityBridge = SecurityBridge(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NATIVE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isDeviceSecure" -> securityBridge.isDeviceSecure(result)
                    "authenticate" -> securityBridge.authenticate(
                        call.argument<String>("reason") ?: "验证身份",
                        result,
                    )
                    "elapsedRealtime" -> result.success(android.os.SystemClock.elapsedRealtime())
                    "randomSalt" -> securityBridge.randomSalt(result)
                    "hashPin" -> securityBridge.hashPin(
                        call.argument<String>("pin") ?: "",
                        call.argument<String>("salt") ?: "",
                        result,
                    )
                    "sealText" -> securityBridge.sealText(
                        call.argument<String>("text") ?: "",
                        result,
                    )
                    "openText" -> securityBridge.openText(
                        call.argument<String>("payload") ?: "",
                        result,
                    )
                    "setSecureScreen" -> securityBridge.setSecureScreen(
                        call.argument<Boolean>("enabled") ?: false,
                        result,
                    )
                    "saveImage" -> saveImage(call.argument<String>("path"), result)
                    "shareImage" -> shareImage(call.argument<String>("path"), result)
                    "openFile" -> openLocalFile(call.argument<String>("path"), result)
                    "shareFile" -> shareAttachment(call.argument<String>("path"), call.argument<String>("title"), result)
                    "openUrl" -> openExternalUrl(call.argument<String>("url"), result)
                    "freeBytes" -> result.success(freeBytesOf(call.argument<String>("path")))
                    "appInfo" -> appInfo(result)
                    // 主页返回：只把任务退到后台，不 finish() Activity。
                    // finish() 会卸载 Flutter 引擎，下次点图标就是冷启动；
                    // 退到后台则保留进程与页面状态，和主流 App 一致。
                    "moveTaskToBack" -> {
                        result.success(moveTaskToBack(true))
                    }
                    // 把主题偏好同步给系统应用级夜间模式（API 31+）：
                    // 系统会持久化并在下次冷启动的启动画面/资源限定符里生效。
                    "setAppNightMode" -> {
                        setAppNightMode(call.argument<String>("mode"))
                        result.success(null)
                    }
                    "consumeSharedContent" -> {
                        result.success(pendingShare)
                        pendingShare = null
                    }
                    "consumeOpenedMarkdown" -> {
                        result.success(pendingOpenMarkdown)
                        pendingOpenMarkdown = null
                    }
                    "consumeOpenedFile" -> {
                        result.success(pendingOpenFile)
                        pendingOpenFile = null
                    }
                    // 整包读写全部走后台线程：附件多、体积大时压缩/解压/
                    // 加解密会持续很久，放在主线程会卡死界面甚至 ANR。
                    "zipTree" -> {
                        val sourceRoot = call.argument<String>("sourceRoot") ?: ""
                        val targetPath = call.argument<String>("targetPath") ?: ""
                        val excludes = call.argument<List<String>>("excludes")
                        val overrides = call.argument<Map<String, String>>("overrides")
                        backupBridge.runInBackground(result) { reply ->
                            backupBridge.zipTree(
                                sourceRoot,
                                targetPath,
                                excludes,
                                overrides,
                                reply,
                            )
                        }
                    }
                    "unzipTo" -> {
                        val zipPath = call.argument<String>("zipPath") ?: ""
                        val destDir = call.argument<String>("destDir") ?: ""
                        backupBridge.runInBackground(result) { reply ->
                            backupBridge.unzipTo(zipPath, destDir, reply)
                        }
                    }
                    "saveFileToUser" -> backupBridge.saveFileToUser(
                        call.argument<String>("sourcePath") ?: "",
                        call.argument<String>("fileName") ?: "backup.zip",
                        call.argument<String>("mimeType") ?: "application/zip",
                        result,
                    )
                    "inspectZip" -> {
                        val zipPath = call.argument<String>("zipPath") ?: ""
                        backupBridge.runInBackground(result) { reply ->
                            backupBridge.inspectZip(zipPath, reply)
                        }
                    }
                    "encryptFile" -> {
                        val sourcePath = call.argument<String>("sourcePath") ?: ""
                        val targetPath = call.argument<String>("targetPath") ?: ""
                        val password = call.argument<String>("password") ?: ""
                        backupBridge.runInBackground(result) { reply ->
                            backupBridge.encryptFile(
                                sourcePath,
                                targetPath,
                                password,
                                reply,
                            )
                        }
                    }
                    "decryptFile" -> {
                        val sourcePath = call.argument<String>("sourcePath") ?: ""
                        val targetPath = call.argument<String>("targetPath") ?: ""
                        val password = call.argument<String>("password") ?: ""
                        backupBridge.runInBackground(result) { reply ->
                            backupBridge.decryptFile(
                                sourcePath,
                                targetPath,
                                password,
                                reply,
                            )
                        }
                    }
                    "pickDirectory" -> backupBridge.pickDirectory(result)
                    "writeToTree" -> {
                        val treeUri = call.argument<String>("treeUri") ?: ""
                        val sourcePath = call.argument<String>("sourcePath") ?: ""
                        val fileName = call.argument<String>("fileName") ?: "backup.zip"
                        val keepPrefix = call.argument<String>("keepPrefix") ?: "xiaoji-"
                        val keep = call.argument<Int>("keep") ?: 3
                        backupBridge.runInBackground(result) { reply ->
                            backupBridge.writeToTree(
                                treeUri,
                                sourcePath,
                                fileName,
                                keepPrefix,
                                keep,
                                reply,
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // 剪贴板通道：Flutter 的 Clipboard 只能取 text/plain，网页复制通常
        // 还带 text/html。这里把 HTML 一并交给 Dart 侧转成 Markdown。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CLIPBOARD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getHtml" -> result.success(readClipboardHtml())
                    "peekClipboard" -> result.success(peekClipboard())
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * 探测剪贴板：只问有没有内容、是什么格式、何时复制，不取内容。
     *
     * Android 12+ 应用调用 getPrimaryClip() 时系统会弹「已读取剪贴板」提示，
     * 而 hasPrimaryClip() / getPrimaryClipDescription() 不会。页面在打开、回前台、
     * 键盘弹出时只需要知道「能不能粘贴」，一律走这里；真正读取只在用户主动
     * 粘贴时发生。
     *
     * 没有窗口焦点时（Android 10+ 限制）按「没有内容」返回，由调用方稍后重试。
     */
    private fun peekClipboard(): Map<String, Any?> {
        return try {
            val manager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            if (!manager.hasPrimaryClip()) {
                mapOf("hasClip" to false)
            } else {
                val description = manager.primaryClipDescription
                mapOf(
                    "hasClip" to true,
                    "hasText" to (description?.hasMimeType(ClipDescription.MIMETYPE_TEXT_PLAIN) == true),
                    "hasHtml" to (description?.hasMimeType(ClipDescription.MIMETYPE_TEXT_HTML) == true),
                    // 复制时间 API 26 起才有；更早的系统退回用标签区分内容。
                    "stamp" to (
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            description?.timestamp
                        } else {
                            null
                        }
                        ),
                    "label" to description?.label,
                )
            }
        } catch (error: Exception) {
            Log.w("XiaojiClipboard", "探测剪贴板失败", error)
            mapOf("hasClip" to false)
        }
    }

    /** 读取剪贴板第一项的 HTML；没有 HTML 风味时返回 null。 */
    private fun readClipboardHtml(): String? {
        return try {
            val manager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val clip = manager.primaryClip
            if (clip == null || clip.itemCount == 0) {
                null
            } else {
                clip.getItemAt(0).htmlText?.takeIf { it.isNotBlank() }
            }
        } catch (error: Exception) {
            Log.w("XiaojiClipboard", "读取剪贴板 HTML 失败", error)
            null
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (::backupBridge.isInitialized &&
            backupBridge.onActivityResult(requestCode, resultCode, data)
        ) {
            return
        }
        if (::securityBridge.isInitialized &&
            securityBridge.onActivityResult(requestCode, resultCode)
        ) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    /**
     * 把 [path] 指向的图片写入系统相册。
     *
     * Android 10+ 走 MediaStore（Pictures/小记），无需存储权限；
     * 更低的系统退回应用专属目录（同样不需要权限，但不在系统相册里），
     * 返回 savedToGallery=false，由 Dart 侧给出对应提示。
     */
    private fun saveImage(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrBlank()) {
            result.error("bad_args", "缺少图片路径", null)
            return
        }
        val source = File(path)
        if (!source.exists()) {
            result.error("missing_file", "图片文件不存在", null)
            return
        }
        try {
            val name = "xiaoji_${System.currentTimeMillis()}.${source.extension.ifBlank { "jpg" }}"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, name)
                    put(MediaStore.Images.Media.MIME_TYPE, mimeTypeFor(source.extension))
                    put(
                        MediaStore.Images.Media.RELATIVE_PATH,
                        Environment.DIRECTORY_PICTURES + "/小记"
                    )
                    // 写入完成前标记 pending，相册不会先看到一个半截文件。
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
                val uri = contentResolver.insert(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    values
                ) ?: throw IllegalStateException("媒体库拒绝写入")
                contentResolver.openOutputStream(uri)?.use { output ->
                    source.inputStream().use { input -> input.copyTo(output) }
                } ?: throw IllegalStateException("无法打开输出流")
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
                result.success(mapOf("savedToGallery" to true, "path" to uri.toString()))
            } else {
                val dir = getExternalFilesDir(Environment.DIRECTORY_PICTURES)
                    ?: throw IllegalStateException("无法访问外部存储")
                dir.mkdirs()
                val target = File(dir, name)
                source.inputStream().use { input ->
                    target.outputStream().use { output -> input.copyTo(output) }
                }
                result.success(
                    mapOf("savedToGallery" to false, "path" to target.absolutePath)
                )
            }
        } catch (e: Exception) {
            result.error("save_failed", e.message ?: "保存失败", null)
        }
    }

    /**
     * 调起系统分享面板，把生成好的分享长图发给其他 App。
     *
     * 图片在应用缓存目录里，通过 FileProvider 换成 content:// 授权 URI，
     * 只授予读取权限、不需要存储权限；系统分享面板会列出所有能收图片的 App。
     */
    private fun shareImage(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrBlank()) {
            result.error("bad_args", "缺少图片路径", null)
            return
        }
        val file = File(path)
        if (!file.exists() || file.length() == 0L) {
            result.error("missing_file", "图片文件不存在", null)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(send, "分享小记")
            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(chooser)
            result.success(true)
        } catch (error: Exception) {
            Log.w("XiaojiShare", "分享图片失败", error)
            result.error("share_failed", error.message ?: "分享失败", null)
        }
    }

    private fun mimeTypeFor(extension: String): String = when (extension.lowercase()) {
        "png" -> "image/png"
        "webp" -> "image/webp"
        "gif" -> "image/gif"
        "heic", "heif" -> "image/heic"
        else -> "image/jpeg"
    }

    /**
     * 用系统 / 第三方应用查看附件（PDF、Office、文本、压缩包等）。
     *
     * 应用私有目录（assets/）不能直接交给别的 App：Dart 侧先把文件拷到缓存
     * 目录，这里再通过 FileProvider 换成 content:// 授权 URI，只授予读取权限，
     * 不需要任何存储权限。没有能处理该类型的应用时返回 `no_viewer`，由 Dart
     * 侧提示用户去装 PDF/Office 查看器。
     */
    private fun openLocalFile(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrBlank()) {
            result.error("bad_args", "缺少文件路径", null)
            return
        }
        val file = File(path)
        if (!file.exists() || file.length() == 0L) {
            result.error("missing_file", "文件不存在", null)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val view = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mimeTypeForDocument(file.extension))
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(view)
            result.success(true)
        } catch (error: ActivityNotFoundException) {
            result.error("no_viewer", "没有可打开此文件的应用", null)
        } catch (error: Exception) {
            Log.w("XiaojiFile", "打开附件失败", error)
            result.error("open_failed", error.message ?: "打开失败", null)
        }
    }

    /**
     * 分享任意附件（ACTION_SEND）：本机没有预览器时的兜底出口。
     *
     * 与 [openLocalFile] 共用 FileProvider 与 MIME 推断：Dart 侧已经把文件
     * 拷到缓存目录，这里只负责换成授权 URI 并拉起系统分享面板。
     */
    private fun shareAttachment(path: String?, title: String?, result: MethodChannel.Result) {
        if (path.isNullOrBlank()) {
            result.error("bad_args", "缺少文件路径", null)
            return
        }
        val file = File(path)
        if (!file.exists() || file.length() == 0L) {
            result.error("missing_file", "文件不存在", null)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = mimeTypeForDocument(file.extension)
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(send, title?.takeIf { it.isNotBlank() } ?: "分享附件")
            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(chooser)
            result.success(true)
        } catch (error: Exception) {
            Log.w("XiaojiFile", "分享附件失败", error)
            result.error("share_failed", error.message ?: "分享失败", null)
        }
    }

    /**
     * 附件扩展名 → MIME。
     *
     * 先查一张常见格式表，再退回系统 [MimeTypeMap]：国产 ROM 自带的查看器
     * （WPS、文件管理）大多能接 PDF / Office / 文本，但个别机型对
     * `text/markdown`、`application/vnd.rar` 这些冷门类型识别不全，这里显式
     * 写死最稳。都识别不出时给通配 MIME，让用户自己选应用。
     */
    private fun mimeTypeForDocument(extension: String): String {
        val ext = extension.lowercase()
        return when (ext) {
            "pdf" -> "application/pdf"
            "doc" -> "application/msword"
            "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            "xls" -> "application/vnd.ms-excel"
            "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
            "ppt" -> "application/vnd.ms-powerpoint"
            "pptx" -> "application/vnd.openxmlformats-officedocument.presentationml.presentation"
            "txt", "log" -> "text/plain"
            "md", "markdown" -> "text/markdown"
            "csv" -> "text/csv"
            "json" -> "application/json"
            "xml" -> "text/xml"
            "html", "htm" -> "text/html"
            "epub" -> "application/epub+zip"
            "zip" -> "application/zip"
            "rar" -> "application/vnd.rar"
            "7z" -> "application/x-7z-compressed"
            "" -> "*/*"
            else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "*/*"
        }
    }

    /**
     * 版本信息：从已安装的 APK 里读，避免 Dart 侧手写版本号与 pubspec 漂移。
     */
    private fun appInfo(result: MethodChannel.Result) {
        try {
            val info = packageManager.getPackageInfo(packageName, 0)
            val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
            result.success(
                mapOf(
                    "versionName" to (info.versionName ?: ""),
                    "versionCode" to versionCode,
                    "packageName" to packageName,
                ),
            )
        } catch (error: Exception) {
            result.error("app_info_failed", error.message, null)
        }
    }

    /**
     * 用系统浏览器/对应 App 打开 http(s)、mailto、tel、sms 链接。
     *
     * 只认这几类协议：正文里的附件链接（assets/…）不能交给 ACTION_VIEW，
     * 否则会弹「没有应用可执行此操作」。
     */
    private fun openExternalUrl(url: String?, result: MethodChannel.Result) {
        if (url.isNullOrBlank()) {
            result.error("bad_args", "缺少链接地址", null)
            return
        }
        // 只放行这几类协议。正文里的链接来自用户输入/粘贴，如果交给
        // ACTION_VIEW 处理 file://、content://、intent:// 等，笔记里的一行
        // 文本就可能触发本机文件或任意组件，属于不该有的攻击面。
        val uri = Uri.parse(url)
        val scheme = uri.scheme?.lowercase()
        if (scheme !in ALLOWED_URL_SCHEMES) {
            result.error("unsupported_scheme", "不支持打开该协议的链接", null)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            result.success(true)
        } catch (e: Exception) {
            result.error("no_handler", e.message ?: "无法打开链接", null)
        }
    }

    override fun onDestroy() {
        // 系统验证页还开着时 Activity 被回收：给 Dart 侧一个结果，
        // 否则解锁按钮会一直停在「验证中」。
        if (::securityBridge.isInitialized) {
            securityBridge.onDestroy()
        }
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleShareIntent(intent)
        handleOpenDocumentIntent(intent)
        val action = intent.getStringExtra(EXTRA_ACTION) ?: return
        val target = channel
        if (target != null) {
            target.invokeMethod("shortcut", action)
        } else {
            pendingAction = action
        }
    }

    /**
     * 系统分享导入：文本、单张/多张图片，以及多选的文件。
     *
     * 原生只负责把外部 URI 拷成本地缓存副本（避免长期持有外部 content://
     * 临时授权），具体写成正文还是附件由 Dart 决定。ACTION_SEND_MULTIPLE
     * 保持用户选择的顺序返回，Dart 按同样顺序排版。
     */
    private fun handleShareIntent(intent: Intent?) {
        when (intent?.action) {
            Intent.ACTION_SEND -> handleSingleShare(intent)
            Intent.ACTION_SEND_MULTIPLE -> handleMultipleShare(intent)
        }
    }

    /** 单条分享：文本 / 图片（图片可同时带一段文案）。 */
    private fun handleSingleShare(intent: Intent) {
        // 少数 App 用 SEND + EXTRA_STREAM 传文件：命中 .md 就当「打开 Markdown」
        // 处理（图片分享的 stream 不是 md，这里会返回 null 继续走原逻辑）。
        val stream = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        if (stream != null) {
            readMarkdownUri(stream)?.let {
                pendingOpenMarkdown = it
                return
            }
        }
        val type = intent.type ?: return
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
            ?.toString()
            ?.trim()
            .orEmpty()
        if (type.startsWith("text/")) {
            if (text.isNotEmpty()) {
                pendingShare = sharePayload(text, emptyList(), 0)
            }
            return
        }
        if (type.startsWith("image/")) {
            val uri = stream ?: return
            val file = copySharedImageToCache(uri)
            if (file == null) {
                // 图片读取失败但还有文案：文案仍然要落成笔记，不能整条丢掉。
                if (text.isNotEmpty()) {
                    pendingShare = sharePayload(text, emptyList(), 1)
                }
                return
            }
            pendingShare = sharePayload(
                text,
                listOf(mapOf("kind" to "image", "path" to file.absolutePath)),
                0,
            )
        }
    }

    /** 多选分享：图片内联、其他文件作附件，顺序与用户选择一致。 */
    private fun handleMultipleShare(intent: Intent) {
        val uris: List<Uri> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                .orEmpty()
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        }
        if (uris.isEmpty()) {
            return
        }
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
            ?.toString()
            ?.trim()
            .orEmpty()
        val items = mutableListOf<Map<String, String>>()
        var skipped = 0
        for (uri in uris) {
            val name = displayNameOf(uri)
            val mime = (contentResolver.getType(uri) ?: "").lowercase()
            val extension = name.substringAfterLast('.', "").lowercase()
            val isImage = mime.startsWith("image/") || extension in IMAGE_EXTENSIONS
            if (isImage) {
                val file = copySharedImageToCache(uri, name)
                if (file == null) {
                    skipped++
                } else {
                    items.add(mapOf("kind" to "image", "path" to file.absolutePath))
                }
            } else {
                val file = copyUriToCache(uri, name, importLimitFor(name, mime))
                if (file == null) {
                    skipped++
                } else {
                    items.add(
                        mapOf(
                            "kind" to "file",
                            "path" to file.absolutePath,
                            "name" to name,
                        ),
                    )
                }
            }
        }
        if (items.isEmpty() && text.isEmpty()) {
            return
        }
        pendingShare = sharePayload(text, items, skipped)
    }

    /** 统一分享结果结构，Dart 侧按同一个协议解析。 */
    private fun sharePayload(
        text: String,
        items: List<Map<String, String>>,
        skipped: Int,
    ): Map<String, Any?> = mapOf(
        "text" to text.ifEmpty { null },
        "items" to items,
        "skipped" to skipped,
    )

    /**
     * 把分享进来的图片拷进缓存。
     *
     * [name] 用来保留真实扩展名（分享 PNG 时不要一律存成 .jpg）；
     * 文件名带纳秒时间戳，连续多张也不会互相覆盖。
     */
    private fun copySharedImageToCache(uri: Uri, name: String? = null): File? {
        return try {
            val rawExtension =
                name?.substringAfterLast('.', "")?.lowercase().orEmpty()
            val extension = if (rawExtension in IMAGE_EXTENSIONS) rawExtension else "jpg"
            val target = File(cacheDir, "share-${System.nanoTime()}.$extension")
            contentResolver.openInputStream(uri)?.use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            }
            val copied = target.takeIf { it.length() > 0 }
            if (copied == null) {
                target.delete()
            }
            copied
        } catch (error: Exception) {
            Log.w("XiaojiShare", "复制分享图片失败", error)
            null
        }
    }

    /**
     * 处理「用其他应用打开 / 分享到小记」送进来的文件。
     *
     * **不设白名单**：任何文件都先落成一条小记（Markdown 读成正文，
     * 其余拷到缓存后由 Dart 决定是内联图片还是附件卡片），避免用户
     * 在「打开方式」里找不到小记。
     *
     * Markdown 优先按 URI 读成字符串而不是长期持有 content:// 授权：微信的
     * 授权是一次性的临时读权限，进程重启后就失效了。其他文件先拷一份
     * 本地副本，导入时再写进笔记的附件目录。
     *
     * 失败时也回传一条带 `error` 的记录，让 Dart 侧能给明确提示，而不是
     * 点了文件却什么反应都没有。
     */
    private fun handleOpenDocumentIntent(intent: Intent?) {
        // 分享图片走 handleShareIntent（可能同时带一段文字）；这里再处理
        // 一次会把同一张图导入两遍。
        if (intent?.action == Intent.ACTION_SEND) {
            val type = intent.type ?: ""
            if (type.startsWith("image/")) {
                return
            }
            // 带正文的文本分享同样由 handleShareIntent 建笔记；只有「纯文件」
            // 分享（没有 EXTRA_TEXT）才在这里按附件导入，避免一条内容两条笔记。
            val sharedText =
                intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            if (type.startsWith("text/") && !sharedText.isNullOrBlank()) {
                return
            }
        }
        val uri = when (intent?.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            else -> null
        } ?: return
        val mime = (intent?.type ?: contentResolver.getType(uri))?.lowercase()
        // Markdown 仍按文本导入（正文直接成为笔记内容）。
        readMarkdownUri(uri, mime)?.let {
            pendingOpenMarkdown = it
            return
        }
        val rawName = displayNameOf(uri)
        // 后缀和 MIME 都认：部分 provider 给的显示名没有扩展名。
        val extension = rawName.substringAfterLast('.', "").lowercase()
        val resolvedExtension =
            if (extension.isEmpty()) extensionForMime(mime) else extension
        // 没有扩展名时按 MIME 补一个，但保留原文件名（附件卡片显示的是它）。
        val name = if (extension.isEmpty() && resolvedExtension != null) {
            "$rawName.$resolvedExtension"
        } else {
            rawName
        }
        // 图片走正文内联，其余都按附件导入详情。
        val kind = if (mime?.startsWith("image/") == true ||
            resolvedExtension in IMAGE_EXTENSIONS
        ) {
            "image"
        } else {
            "file"
        }
        // 大小上限：普通附件 200 MB，视频 2 GB（与 Dart 侧 importAttachment 同一套规则）。
        val limit = importLimitFor(name, mime)
        val declaredSize = sizeOf(uri)
        if (declaredSize != null && declaredSize > limit) {
            Log.w("XiaojiOpen", "文件过大，未导入：$name（$declaredSize 字节）")
            pendingOpenFile = mapOf("name" to name, "error" to "too_large", "limitBytes" to limit)
            return
        }
        // provider 不提供 SIZE 时，超限要到拷完才发现：这里记下来，
        // 让 Dart 侧提示「超过上限」而不是含糊的「读取失败」。
        var tooLarge = false
        val file = copyUriToCache(uri, name, limit) { tooLarge = true }
        if (file == null) {
            if (tooLarge) {
                pendingOpenFile = mapOf("name" to name, "error" to "too_large", "limitBytes" to limit)
                return
            }
            Log.w("XiaojiOpen", "复制外部文件失败，未导入：$name")
            pendingOpenFile = mapOf("name" to name, "error" to "copy_failed")
            return
        }
        pendingOpenFile = mapOf(
            "name" to name,
            "path" to file.absolutePath,
            "mime" to (mime ?: ""),
            "kind" to kind,
        )
    }

    /**
     * 把外部文档拷进应用缓存，返回可长期读取的本地文件。
     *
     * 不直接把 content:// 交给预览页/系统查看器：微信等 App 给的是一次性
     * 临时读权限，进程重启或页面重建后就失效；缓存副本也避免长期持有外部授权。
     */
    private fun copyUriToCache(
        uri: Uri,
        name: String,
        limit: Long = importLimitFor(name, null),
        onTooLarge: () -> Unit = {},
    ): File? {
        val declaredSize = sizeOf(uri)
        if (declaredSize != null && declaredSize > limit) {
            Log.w("XiaojiOpen", "文件过大，跳过预览：$name（$declaredSize 字节）")
            onTooLarge()
            return null
        }
        return try {
            val safeName = name.substringAfterLast('/').ifBlank { "attachment.pdf" }
            val target = File(cacheDir, "open-${System.currentTimeMillis()}-$safeName")
            val input = (
                if (uri.scheme == "file") {
                    uri.path?.let { path ->
                        File(path).takeIf { it.exists() }?.inputStream()
                    }
                } else {
                    contentResolver.openInputStream(uri)
                }
                ) ?: return null
            input.use { source ->
                target.outputStream().use { sink -> source.copyTo(sink) }
            }
            if (target.length() == 0L) {
                target.delete()
                Log.w("XiaojiOpen", "文件为空：$name")
                null
            } else if (target.length() > limit) {
                target.delete()
                Log.w("XiaojiOpen", "文件过大：$name")
                onTooLarge()
                null
            } else {
                target
            }
        } catch (error: Exception) {
            Log.w("XiaojiOpen", "复制外部文件失败：$name", error)
            null
        }
    }

    /**
     * 某个目录所在分区的剩余可用空间；目录不存在或读取失败时返回 null。
     *
     * 备份前用它判断「放不放得下」，不够就不开始，而不是写一半失败。
     */
    private fun freeBytesOf(path: String?): Long? {
        if (path.isNullOrBlank()) {
            return null
        }
        return try {
            // StatFs 要求路径存在：目录被删时逐级向上找到存在的祖先。
            var directory = File(path)
            while (!directory.exists() && directory.parentFile != null) {
                directory = directory.parentFile
            }
            StatFs(directory.absolutePath).availableBytes
        } catch (error: Exception) {
            Log.w("XiaojiStorage", "读取剩余空间失败", error)
            null
        }
    }

    /** 查询外部文件大小；部分 provider 不提供 SIZE 时返回 null。 */
    private fun sizeOf(uri: Uri): Long? {
        return try {
            if (uri.scheme == "file") {
                uri.path?.let { path ->
                    File(path).takeIf { it.exists() }?.length()
                }
            } else {
                contentResolver.query(
                    uri,
                    arrayOf(OpenableColumns.SIZE),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val index = cursor.getColumnIndex(OpenableColumns.SIZE)
                        if (index >= 0 && !cursor.isNull(index)) {
                            cursor.getLong(index)
                        } else {
                            null
                        }
                    } else {
                        null
                    }
                }
            }
        } catch (error: Exception) {
            Log.w("XiaojiOpen", "读取文件大小失败", error)
            null
        }
    }

    /**
     * 读 Markdown 文件，返回 {name, text}。
     *
     * 扩展名优先；显示名没有后缀时再看 MIME（部分网盘/聊天 App 只给
     * `text/markdown`，文件名里不带 `.md`）。
     */
    private fun readMarkdownUri(uri: Uri, mimeHint: String? = null): Map<String, Any?>? {
        val name = displayNameOf(uri)
        val lower = name.lowercase()
        val isMarkdown = lower.endsWith(".md") ||
            lower.endsWith(".markdown") ||
            (name.substringAfterLast('.', "").isEmpty() &&
                (mimeHint == "text/markdown" || mimeHint == "text/x-markdown"))
        if (!isMarkdown) {
            return null
        }
        return try {
            val bytes: ByteArray? = if (uri.scheme == "file") {
                uri.path?.let { path -> File(path).takeIf { it.exists() }?.readBytes() }
            } else {
                contentResolver.openInputStream(uri)?.use { it.readBytes() }
            }
            if (bytes == null) {
                null
            } else if (bytes.size > MAX_MARKDOWN_BYTES) {
                Log.w("XiaojiOpen", "Markdown 文件过大：$name")
                null
            } else {
                // 去掉 UTF-8 BOM：编辑器里出现一个看不见的字符会像「多了一个方块」。
                val text = String(bytes, Charsets.UTF_8).removePrefix("\uFEFF")
                if (text.isBlank()) null else mapOf("name" to name, "text" to text)
            }
        } catch (error: Exception) {
            Log.w("XiaojiOpen", "读取 Markdown 失败", error)
            null
        }
    }

    /** 文件显示名：优先 content provider 的 DISPLAY_NAME，退回 URI 末段。 */
    private fun displayNameOf(uri: Uri): String {
        if (uri.scheme == "file") {
            return uri.lastPathSegment?.substringAfterLast('/') ?: FALLBACK_MARKDOWN_NAME
        }
        try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) {
                        val value = cursor.getString(index)
                        if (!value.isNullOrBlank()) {
                            return value
                        }
                    }
                }
            }
        } catch (error: Exception) {
            Log.w("XiaojiOpen", "读取文件名失败", error)
        }
        return uri.lastPathSegment?.substringAfterLast('/') ?: FALLBACK_MARKDOWN_NAME
    }

    /**
     * 启动窗口底色：按 settings.json 里的主题/密度取与 App 首页一致的色值。
     *
     * 资源限定符只能跟随系统 uiMode，而 App 主题由 settings.themeMode 决定；
     * 两者相反时（例如系统浅色、App 深色）启动窗口会闪一下。这里在
     * onCreate 里直接覆盖窗口背景；API 31+ 另由 [setAppNightMode] 把
     * 应用级夜间模式交给系统持久化，启动画面也一起跟随。
     */
    private fun applyWindowBackgroundFromSettings() {
        try {
            window.setBackgroundDrawable(ColorDrawable(launchBackgroundColor()))
        } catch (error: Exception) {
            Log.w("XiaojiTheme", "设置启动窗口底色失败", error)
        }
    }

    /** 与 Dart 侧 AppColors / ListDensity 的首页底色保持一致。 */
    private fun launchBackgroundColor(): Int {
        return try {
            val file = File(getDir("flutter", Context.MODE_PRIVATE), "Xiaoji/settings.json")
            if (!file.exists()) {
                return resources.getColor(R.color.launch_background, theme)
            }
            val json = JSONObject(file.readText())
            val themeMode = json.optString("theme", "system")
            val systemDark = (resources.configuration.uiMode and
                Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
            val dark = when (themeMode) {
                "dark" -> true
                "light" -> false
                else -> systemDark
            }
            val compact = json.optString("density", "comfortable") == "compact"
            when {
                dark && compact -> 0xFF1A1A1A.toInt()
                dark -> 0xFF000000.toInt()
                compact -> 0xFFFFFFFF.toInt()
                else -> 0xFFF1F3F5.toInt()
            }
        } catch (error: Exception) {
            Log.w("XiaojiTheme", "读取启动底色失败", error)
            resources.getColor(R.color.launch_background, theme)
        }
    }

    /**
     * 把 App 的主题偏好同步成 Android 应用级夜间模式（API 31+）。
     *
     * 系统会持久化该值，并应用到下次冷启动的启动画面与资源限定符；
     * 低版本保持系统默认（启动窗口底色已由 [applyWindowBackgroundFromSettings]
     * 覆盖）。
     */
    private fun setAppNightMode(mode: String?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            return
        }
        val target = when (mode) {
            "light" -> UiModeManager.MODE_NIGHT_NO
            "dark" -> UiModeManager.MODE_NIGHT_YES
            else -> UiModeManager.MODE_NIGHT_AUTO
        }
        try {
            val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            if (prefs.getInt(KEY_APP_NIGHT_MODE, Int.MIN_VALUE) == target) {
                return
            }
            val manager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager ?: return
            manager.setApplicationNightMode(target)
            prefs.edit().putInt(KEY_APP_NIGHT_MODE, target).apply()
        } catch (error: Exception) {
            Log.w("XiaojiTheme", "同步应用夜间模式失败", error)
        }
    }

    companion object {
        private const val CHANNEL = "xiaoji/shortcuts"
        private const val NATIVE_CHANNEL = "xiaoji/native"
        private const val CLIPBOARD_CHANNEL = "xiaoji/clipboard"
        private const val PREFS_NAME = "xiaoji_theme"
        private const val KEY_APP_NIGHT_MODE = "app_night_mode"

        /** 快捷方式 / 桌面小组件带过来的动作 extra。 */
        const val EXTRA_ACTION = "xiaoji.action"

        /** 动作值：新建一条小记。 */
        const val ACTION_NEW_NOTE = "new_note"

        /** 动作值：新建一条待办（正文预填 `- [ ] `，由 Dart 侧写入）。 */
        const val ACTION_NEW_TODO = "new_todo"

        /** 允许交给系统浏览器/拨号/SMS 的协议。 */
        private val ALLOWED_URL_SCHEMES =
            setOf("http", "https", "mailto", "tel", "sms", "smsto")

        /** 单篇导入的 Markdown 体积上限：超过这个值多半是误分享的大文件。 */
        private const val MAX_MARKDOWN_BYTES = 5 * 1024 * 1024

        /** 外部文件导入的体积上限：普通附件 200 MB，视频 2 GB。 */
        private const val MAX_OPEN_FILE_BYTES = 200L * 1024 * 1024
        private const val MAX_VIDEO_BYTES = 2L * 1024 * 1024 * 1024

        /** 按扩展名识别视频（部分 provider 的 MIME 不可靠）。 */
        private val VIDEO_EXTENSIONS = setOf(
            "mp4", "mov", "mkv", "avi", "webm", "3gp", "3g2", "m4v", "flv", "wmv",
            "ts", "mts", "ogv",
        )

        /** 这个文件适用的大小上限：视频放宽到 2 GB，其余 200 MB。 */
        private fun importLimitFor(name: String, mime: String?): Long {
            val isVideo = mime?.startsWith("video/") == true ||
                name.substringAfterLast('.', "").lowercase() in VIDEO_EXTENSIONS
            return if (isVideo) MAX_VIDEO_BYTES else MAX_OPEN_FILE_BYTES
        }

        /** 按扩展名识别图片（部分 provider 的 MIME 不可靠）。 */
        private val IMAGE_EXTENSIONS = setOf(
            "jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "heif", "avif",
        )

        private fun extensionForMime(mime: String?): String? = when (mime) {
            "application/pdf" -> "pdf"
            "text/plain" -> "txt"
            "text/csv" -> "csv"
            "text/html" -> "html"
            "text/xml", "application/xml" -> "xml"
            "application/json" -> "json"
            "application/msword" -> "doc"
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> "docx"
            "application/vnd.ms-excel" -> "xls"
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" -> "xlsx"
            "application/vnd.ms-powerpoint" -> "ppt"
            "application/vnd.openxmlformats-officedocument.presentationml.presentation" -> "pptx"
            "application/rtf" -> "rtf"
            "application/vnd.oasis.opendocument.text" -> "odt"
            "application/vnd.oasis.opendocument.spreadsheet" -> "ods"
            "application/vnd.oasis.opendocument.presentation" -> "odp"
            else -> null
        }

        /** 取不到文件名时的兜底名字。 */
        private const val FALLBACK_MARKDOWN_NAME = "导入的笔记.md"
    }
}
