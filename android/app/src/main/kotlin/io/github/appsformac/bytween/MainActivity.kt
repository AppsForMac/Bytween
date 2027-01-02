package io.github.appsformac.bytween

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.OpenableColumns
import android.provider.Settings
import android.system.Os
import android.system.OsConstants
import android.view.DragEvent
import android.view.View
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

class UpdateProvider : androidx.core.content.FileProvider()

class MainActivity : FlutterActivity() {
    // Select the renderer before the first Flutter engine starts. See flutter/flutter#157113.
    override fun getFlutterEngineFlags(): List<String> {
        val flags = super.getFlutterEngineFlags()
        if (!Build.MANUFACTURER.equals("NVIDIA", ignoreCase = true) ||
            !Build.MODEL.startsWith("SHIELD", ignoreCase = true) ||
            !PlatformChannel.isTv(this)
        ) return flags

        return flags.filterNot { it.startsWith("--enable-impeller=") } + "--enable-impeller=false"
    }

    private data class Selection(
        val method: String,
        val directory: File,
        val result: MethodChannel.Result,
        val documents: File? = null,
    )

    private val files = Executors.newSingleThreadExecutor()
    private var pending: Selection? = null
    private val openDocuments = mutableMapOf<Int, ParcelFileDescriptor>()

    // At the root behave like Home. Finishing destroys the receiver and
    // transfer service. Flutter still pops dialogs and nested routes first.
    override fun popSystemNavigator(): Boolean = moveTaskToBack(true)

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // Flutter plugins handle notification actions in super.onNewIntent.
        // Only a real share should ask Dart to consume the current intent.
        if (intent.action == Intent.ACTION_SEND || intent.action == Intent.ACTION_SEND_MULTIPLE) {
            channel?.invokeMethod("shareAvailable", null)
        } else {
            openTransfers()
        }
    }

    private fun openTransfers(): Boolean {
        if (intent?.action != TransferService.OPEN) return false
        val bridge = channel ?: return false
        setIntent(Intent(this, MainActivity::class.java))
        bridge.invokeMethod("openTransfers", null)
        return true
    }

    private var channel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        PlatformChannel.register(this, flutterEngine.dartExecutor.binaryMessenger)
        val bridge =MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "io.github.appsformac.bytween/files")
        channel = bridge
        TransferService.pauseTransfers = { channel?.invokeMethod("pauseActiveTransfers", null) }
        bridge.setMethodCallHandler { call, result ->
                val method = call.method
                if (method == "openProject" || method == "installUpdate") {
                    try {
                        if (method == "openProject") {
                            val link = call.arguments as String
                            require(link in listOf("https://buymeacoffee.com/samaypandey", "https://github.com/AppsForMac/Bytween"))
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link)))
                        } else {
                            val apk = File(call.arguments as String).canonicalFile
                            require(apk.parentFile?.parentFile == File(cacheDir, "bytween-updates").canonicalFile)
                            require(apk.isFile && apk.extension == "apk")
                            if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                                startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.updates", apk)
                            startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        result.error("unavailable", "No suitable system handler.", null)
                    }
                    return@setMethodCallHandler
                }
                if (method == "openTransferNotificationSettings") {
                    try {
                        val settings = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        } else {
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                        }
                        startActivity(settings)
                        result.success(null)
                    } catch (_: ActivityNotFoundException) {
                        result.error("notifications", "Android notification settings are unavailable.", null)
                    }
                    return@setMethodCallHandler
                }
                if (method == "configureMobileDrop") {
                    configureMobileDrop((call.arguments as? String)?.let(::File))
                    result.success(null)
                    return@setMethodCallHandler
                }
                if (method == "updateTransferStatus") {
                    val status = call.argument<String>("state")?.takeUnless { it == "idle" }?.let {
                        TransferStatus(
                            state = it,
                            count = call.argument<Number>("count")?.toInt() ?: 0,
                            percent = call.argument<Number>("percent")?.toInt()?.coerceIn(0, 100),
                            etaSeconds = call.argument<Number>("etaSeconds")?.toLong()?.takeIf { seconds -> seconds > 0 },
                        )
                    }
                    val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                    if (status?.active == true) window.addFlags(flag) else window.clearFlags(flag)
                    TransferService.update(this, status)
                    openTransfers()
                    result.success(null)
                    return@setMethodCallHandler
                }
                if (method == "openDocumentSource") {
                    documentAction(result) {
                        val uri = Uri.parse(File(call.arguments as String).readText())
                        require(uri.scheme == "content")
                        val descriptor = openSeekable(uri)
                            ?: error("The selected document is no longer accessible.")
                        openDocuments[descriptor.fd] = descriptor
                        descriptor.fd
                    }
                    return@setMethodCallHandler
                }
                if (method == "closeDocumentSource") {
                    documentAction(result) { openDocuments.remove(call.arguments as Int)?.close(); null }
                    return@setMethodCallHandler
                }
                if (method == "cleanDocumentDrafts") {
                    val root = File(requireNotNull(call.argument<String>("root")))
                    val keep = requireNotNull(call.argument<List<String>>("keep")).toSet()
                    documentAction(result) {
                        cleanDocuments(root, keep)
                        null
                    }
                    return@setMethodCallHandler
                }
                if (method == "releaseDocumentSource") {
                    documentAction(result) {
                        val marker = File(requireNotNull(call.argument<String>("path")))
                        val root = File(requireNotNull(call.argument<String>("root")))
                        releaseDocument(root, marker)
                        null
                    }
                    return@setMethodCallHandler
                }
                if (method == "takeSharedItems") {
                    val shared = intent
                    if (shared == null || shared.action !in setOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    setIntent(Intent(this, MainActivity::class.java))
                    val target = File(requireNotNull(call.argument<String>("target")))
                    val documents = File(requireNotNull(call.argument<String>("documents")))
                    documentAction(result) {
                        val uris = selectedUris(shared, fromShare = true)
                        when {
                            uris.isNotEmpty() -> mapOf("paths" to importFiles(uris, target, documents))
                            shared.action == Intent.ACTION_SEND && shared.type?.startsWith("text/") == true -> {
                                val text = shared.getCharSequenceExtra(Intent.EXTRA_TEXT)
                                    ?: shared.clipData?.let { if (it.itemCount > 0) it.getItemAt(0).text else null }
                                text?.toString()?.let { mapOf("text" to it) }
                            }
                            else -> null
                        }
                    }
                    return@setMethodCallHandler
                }
                if (method == "exportTv" && PlatformChannel.isTv(this)) {
                    val source = File(call.arguments as String)
                    documentAction(result) { exportTv(source) }
                    return@setMethodCallHandler
                }
                if (method == "saveReceived") {
                    val source = File(requireNotNull(call.argument<String>("source")))
                    val target = requireNotNull(call.argument<String>("uri"))
                    documentAction(result) {
                        if (target == "downloads") {
                            check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                            exportTv(source)
                        } else {
                            exportFolder(Uri.parse(target), source)
                            source.name
                        }
                    }
                    return@setMethodCallHandler
                }
                if (method == "releaseSaveFolder") {
                    val tree = Uri.parse(requireNotNull(call.argument<String>("uri")))
                    val documents = File(requireNotNull(call.argument<String>("documents")))
                    documentAction(result) {
                        contentResolver.releasePersistableUriPermission(tree, Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                        releaseTree(documents, tree)
                        null
                    }
                    return@setMethodCallHandler
                }
                if (method == "supportsDownloads") {
                    result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                    return@setMethodCallHandler
                }
                if (method !in setOf("importFiles", "importFolder", "exportFolder", "chooseSaveFolder")) {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (pending != null) {
                    result.error("busy", "A file operation is already running.", null)
                    return@setMethodCallHandler
                }
                val path = call.arguments as? String ?: call.argument<String>("target")
                if (path == null) {
                    result.error("path", "A local folder was not supplied.", null)
                    return@setMethodCallHandler
                }
                val intent = if (method == "importFiles") {
                    Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                        type = "*/*"
                        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    }
                } else {
                    Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        if (method == "chooseSaveFolder") addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                        if (method == "importFolder") addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                }
                intent.putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                val documents = (call.arguments as? Map<*, *>)?.get("documents") as? String
                pending = Selection(method, File(path), result, documents?.let(::File))
                try {
                    startActivityForResult(intent, PICK_REQUEST)
                } catch (error: Exception) {
                    pending = null
                    result.error("picker", "The system file picker is unavailable.", null)
                }
            }
    }

    override fun onResume() {
        super.onResume()
    }

    @Deprecated("Invoked by Android for the system document chooser.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_REQUEST) return
        val selection = pending ?: return
        if (resultCode != Activity.RESULT_OK || data == null) {
            pending = null
            selection.result.success(when (selection.method) {
                "chooseSaveFolder" -> null
                "exportFolder" -> false
                else -> emptyList<String>()
            })
            return
        }
        files.execute {
            try {
                val result = when (selection.method) {
                    "chooseSaveFolder" -> {
                        val tree = requireNotNull(data.data)
                        val doc = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                        val label = contentResolver.query(doc, arrayOf(Document.COLUMN_DISPLAY_NAME,
                            Document.COLUMN_FLAGS), null, null, null)?.use {
                            check(it.moveToFirst() && (it.getInt(1) and Document.FLAG_DIR_SUPPORTS_CREATE) != 0) {
                                "Choose a writable folder."
                            }
                            it.getString(0)
                        } ?: error("Cannot read this folder.")
                        contentResolver.takePersistableUriPermission(tree,
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                        mapOf("uri" to tree.toString(), "label" to label)
                    }
                    "importFiles" -> importFiles(selectedUris(data), selection.directory, selection.documents)
                    "importFolder" -> importFolder(requireNotNull(data.data), selection.directory, documents = selection.documents)
                    else -> exportFolder(requireNotNull(data.data), selection.directory)
                }
                runOnUiThread {
                    pending = null
                    selection.result.success(result)
                }
            } catch (error: Exception) {
                runOnUiThread {
                    pending = null
                    selection.result.error("files", error.message ?: "File access failed.", null)
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun selectedUris(data: Intent, fromShare: Boolean = false): List<Uri> {
        val clip = data.clipData
        val uris = if (clip == null) emptyList() else
            (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
        return uris.ifEmpty {
            when {
                !fromShare -> listOfNotNull(data.data)
                data.action == Intent.ACTION_SEND_MULTIPLE -> data.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
                else -> listOfNotNull(data.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
            }
        }.filter { it.scheme == "content" }.distinct()
    }

    private fun importFiles(uris: List<Uri>, target: File, documents: File?): List<String> {
        require(uris.size <= MAX_ENTRIES) { "A batch supports up to 10,000 entries." }
        if (uris.isEmpty()) return emptyList()
        return uris.map { uri ->
            val name = displayName(uri)
            if (documents != null && persistSeekable(uri)) {
                check(documents.mkdirs() || documents.isDirectory)
                unique(documents, name).apply { writeText(uri.toString()) }.absolutePath
            } else {
                check(target.mkdirs() || target.isDirectory)
                unique(target, name).apply { copyToFile(uri, this) }.absolutePath
            }
        }
    }

    private fun openSeekable(uri: Uri): ParcelFileDescriptor? {
        val descriptor = contentResolver.openFileDescriptor(uri, "r") ?: return null
        try {
            check(OsConstants.S_ISREG(Os.fstat(descriptor.fileDescriptor).st_mode))
            Os.lseek(descriptor.fileDescriptor, 0, OsConstants.SEEK_SET)
            // Dart opens independent read handles for parallel chunks.
            File("/proc/self/fd/${descriptor.fd}").inputStream().use { }
            return descriptor
        } catch (_: Exception) {
            descriptor.close()
            return null
        }
    }

    private fun persistSeekable(uri: Uri): Boolean = runCatching {
        openSeekable(uri)?.use {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            true
        } ?: false
    }.getOrDefault(false)

    // Only direct file markers and .tree-grant represent persisted grants.
    // Nested document URIs share that single grant. Never revoke one still
    // referenced by a different draft or resumable job.
    private fun retainedForSaving(uri: Uri) = contentResolver.persistedUriPermissions.any {
        it.uri == uri && it.isWritePermission
    }

    private fun cleanDocuments(root: File, keep: Set<String>) {
        val id = Regex("[a-zA-Z0-9_-]{32}")
        val candidates = mutableSetOf<String>()
        for (group in root.listFiles() ?: return) {
            if (!id.matches(group.name) || group.name in keep || group.canonicalFile != group.absoluteFile) continue
            val markers = group.listFiles()?.filter { it.isFile } ?: continue
            val grants = markers.map { it.readText() }
            if (group.deleteRecursively()) candidates.addAll(grants)
        }
        if (candidates.isEmpty()) return
        for (group in root.listFiles() ?: return) {
            for (marker in group.listFiles() ?: return) {
                if (marker.isFile) candidates.remove(marker.readText())
            }
        }
        for (value in candidates) runCatching {
            if (!retainedForSaving(Uri.parse(value))) {
                contentResolver.releasePersistableUriPermission(Uri.parse(value), Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
    }

    private fun releaseDocument(root: File, marker: File) {
        require(marker.canonicalPath.startsWith(root.canonicalPath + File.separator))
        if (marker.isDirectory) {
            val group = marker.parentFile?.parentFile ?: return
            if (group.parentFile != root || marker.parentFile?.name != "tree") return
            val grant = File(group, ".tree-grant")
            if (!grant.isFile) return
            val tree = Uri.parse(grant.readText())
            if (group.deleteRecursively()) releaseTree(root, tree)
            return
        }
        if (!marker.isFile) return
        val uri = marker.readText()
        check(marker.delete())
        marker.parentFile?.delete()
        if (root.walkTopDown().maxDepth(2).filter { it.isFile }.none { runCatching { it.readText() }.getOrNull() == uri }) {
            runCatching { contentResolver.releasePersistableUriPermission(Uri.parse(uri), Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        }
    }

    private fun documentAction(result: MethodChannel.Result, action: () -> Any?) {
        files.execute {
            try {
                val value = action()
                runOnUiThread { result.success(value) }
            } catch (error: Exception) {
                runOnUiThread { result.error("files", error.message ?: "File access failed.", null) }
            }
        }
    }

    private fun configureMobileDrop(root: File?) {
        val content = findViewById<View>(android.R.id.content) ?: return
        if (root == null) {
            content.setOnDragListener(null)
            return
        }
        content.setOnDragListener { _, event ->
            when (event.action) {
                DragEvent.ACTION_DRAG_STARTED -> event.clipDescription?.hasMimeType("*/*") == true
                DragEvent.ACTION_DRAG_ENTERED -> {
                    channel?.invokeMethod("mobileDropHover", true)
                    true
                }
                DragEvent.ACTION_DRAG_EXITED, DragEvent.ACTION_DRAG_ENDED -> {
                    channel?.invokeMethod("mobileDropHover", false)
                    true
                }
                DragEvent.ACTION_DROP -> stageDrop(event, root)
                else -> true
            }
        }
    }

    private fun stageDrop(event: DragEvent, root: File): Boolean {
        val data = event.clipData ?: return false
        val uris = (0 until data.itemCount).mapNotNull { data.getItemAt(it).uri }
            .filter { it.scheme == "content" }.distinct()
        if (uris.isEmpty()) return false
        val permission = requestDragAndDropPermissions(event) ?: return false
        channel?.invokeMethod("mobileDropHover", false)
        val target = File(root, UUID.randomUUID().toString())
        files.execute {
            try {
                check(target.mkdirs()) { "Could not prepare the dropped files." }
                val count = intArrayOf(0)
                val paths = uris.map { uri ->
                    if (DocumentsContract.isTreeUri(uri) &&
                        (!DocumentsContract.isDocumentUri(this, uri) || contentResolver.getType(uri) == Document.MIME_TYPE_DIR)
                    ) {
                        importFolder(uri, target, count).single()
                    } else {
                        countEntry(count)
                        unique(target, displayName(uri)).apply { copyToFile(uri, this) }.absolutePath
                    }
                }
                runOnUiThread {
                    val bridge = channel
                    if (bridge == null) {
                        Thread { target.deleteRecursively() }.start()
                    } else {
                        bridge.invokeMethod("mobileDropFiles", paths)
                    }
                }
            } catch (error: Exception) {
                target.deleteRecursively()
                runOnUiThread {
                    channel?.invokeMethod("mobileDropError", error.message ?: "Could not open the dropped items.")
                }
            } finally {
                runOnUiThread { permission.release() }
            }
        }
        return true
    }

    override fun onDestroy() {
        channel = null
        TransferService.pauseTransfers = null
        TransferService.update(this, null)
        files.execute {
            openDocuments.values.forEach { runCatching { it.close() } }
            openDocuments.clear()
        }
        files.shutdown()
        super.onDestroy()
    }

    private fun releaseTree(root: File, tree: Uri) {
        if (retainedForSaving(tree)) return
        val groups = root.listFiles() ?: return
        if (groups.any { File(it, ".tree-grant").let { grant -> grant.isFile && grant.readText() == tree.toString() } }) return
        runCatching { contentResolver.releasePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
    }

    private class NeedsCopy : Exception()

    private fun importFolder(tree: Uri, target: File, count: IntArray = intArrayOf(0), documents: File? = null): List<String> {
        val id = if (DocumentsContract.isDocumentUri(this, tree)) {
            DocumentsContract.getDocumentId(tree)
        } else {
            DocumentsContract.getTreeDocumentId(tree)
        }
        val uri = DocumentsContract.buildDocumentUriUsingTree(tree, id)
        // A single persisted tree permission covers all the children. Keep
        // the grant outside the selected root so it can never be sent.
        if (documents != null && runCatching {
                contentResolver.takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }.isSuccess) {
            var ready = false
            try {
                val parent = File(documents, "tree")
                check(parent.mkdirs())
                File(documents, ".tree-grant").writeText(tree.toString())
                val selected = unique(parent, displayName(uri))
                importTree(tree, id, selected, 0, intArrayOf(0), true)
                ready = true
                return listOf(selected.absolutePath)
            } catch (_: NeedsCopy) {
                // Some providers expose pipes. They need a local snapshot for resume.
            } finally {
                if (!ready) {
                    documents.deleteRecursively()
                    documents.parentFile?.let { releaseTree(it, tree) }
                }
            }
        }
        check(target.mkdirs() || target.isDirectory)
        val root = unique(target, displayName(uri))
        importTree(tree, id, root, 0, count)
        return listOf(root.absolutePath)
    }

    private fun importTree(tree: Uri, id: String, folder: File, depth: Int, count: IntArray, reference: Boolean = false) {
        check(depth < 32) { "The selected folder is nested too deeply." }
        countEntry(count)
        check(folder.mkdir())
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        val projection = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE)
        val cursor = contentResolver.query(children, projection, null, null, null)
            ?: error("Could not open a selected folder.")
        cursor.use {
            while (it.moveToNext()) {
                val childId = it.getString(0)
                val child = unique(folder, it.getString(1) ?: "Untitled")
                if (it.getString(2) == Document.MIME_TYPE_DIR) {
                    importTree(tree, childId, child, depth + 1, count, reference)
                } else {
                    countEntry(count)
                    val uri = DocumentsContract.buildDocumentUriUsingTree(tree, childId)
                    if (reference) {
                        val descriptor = runCatching { openSeekable(uri) }.getOrNull() ?: throw NeedsCopy()
                        descriptor.close()
                        child.writeText(uri.toString())
                    } else {
                        val sizeIndex = it.getColumnIndex(Document.COLUMN_SIZE)
                        if (sizeIndex >= 0 && !it.isNull(sizeIndex)) {
                            check(it.getLong(sizeIndex) <= folder.usableSpace) { "Not enough space to prepare this folder." }
                        }
                        copyToFile(uri, child)
                    }
                }
            }
        }
    }

    private fun countEntry(count: IntArray) {
        count[0]++
        require(count[0] <= MAX_ENTRIES) { "A batch supports up to 10,000 entries." }
    }

    private fun copyToFile(uri: Uri, file: File) {
        val input = contentResolver.openInputStream(uri) ?: error("Could not read a selected file.")
        input.use { source -> file.outputStream().use { output -> source.copyTo(output, BUFFER) } }
    }

    private fun displayName(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) return it.getString(0) ?: "Untitled"
        }
        return "Untitled"
    }

    private fun unique(directory: File, original: String): File {
        val name = original.replace('/', '_').replace('\\', '_').replace('\u0000', '_')
            .takeIf { it.isNotBlank() && it != "." && it != ".." } ?: "Untitled"
        var candidate = File(directory, name)
        var index = 2
        while (candidate.exists()) candidate = File(directory, "${index++} - $name")
        return candidate
    }

    // TVs may lack a document picker. Keep the inbox original even when
    // an explicit export or an opted-in Downloads copy fails.
    private fun exportTv(source: File): String {
        val batch = "Bytween/" + UUID.randomUUID().toString().take(12)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            val base = getExternalFilesDir(android.os.Environment.DIRECTORY_DOWNLOADS)
                ?: error("External storage unavailable.")
            val out = File(base, batch)
            source.copyRecursively(out, overwrite = false)
            return out.absolutePath
        }
        val downloads = android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI
        val root = android.os.Environment.DIRECTORY_DOWNLOADS + "/" + batch
        var count = 0
        source.walkTopDown().onFail { _, error -> throw error }.filter { it.isFile }.forEach { file ->
            val path = file.relativeTo(source).parent
            val metadata = android.content.ContentValues().apply {
                put(android.provider.MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                put(android.provider.MediaStore.MediaColumns.RELATIVE_PATH, if (path == null) root else "$root/$path")
                put(android.provider.MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(downloads, metadata) ?: error("Downloads unavailable.")
            try {
                val output = contentResolver.openOutputStream(uri) ?: error("Could not open Downloads.")
                output.use { dest -> file.inputStream().use { it.copyTo(dest, BUFFER) } }
                metadata.clear()
                metadata.put(android.provider.MediaStore.MediaColumns.IS_PENDING, 0)
                check(contentResolver.update(uri, metadata, null, null) == 1)
                count++
            } catch (error: Exception) {
                runCatching { contentResolver.delete(uri, null, null) }
                throw error
            }
        }
        if (count == 0) error("There are no files to export.")
        return root
    }

    private fun exportFolder(tree: Uri, source: File): Boolean {
        val destination = DocumentsContract.buildDocumentUriUsingTree(
            tree, DocumentsContract.getTreeDocumentId(tree))
        val root = DocumentsContract.createDocument(contentResolver, destination,
            Document.MIME_TYPE_DIR, source.name) ?: error("Could not create the export folder.")
        try {
            exportContents(source, root)
        } catch (error: Exception) {
            runCatching { DocumentsContract.deleteDocument(contentResolver, root) }
            throw error
        }
        return true
    }

    private fun exportContents(source: File, parent: Uri) {
        for (file in source.listFiles() ?: error("Could not read the received folder.")) {
            val mime = if (file.isDirectory) Document.MIME_TYPE_DIR else "application/octet-stream"
            val target = DocumentsContract.createDocument(contentResolver, parent, mime, file.name)
                ?: error("Could not create an exported item.")
            if (file.isDirectory) {
                exportContents(file, target)
            } else {
                val output = contentResolver.openOutputStream(target)
                    ?: error("Could not open an exported file.")
                output.use { stream -> file.inputStream().use { it.copyTo(stream, BUFFER) } }
            }
        }
    }

    companion object {
        private const val PICK_REQUEST = 4121
        private const val MAX_ENTRIES = 10000
        private const val BUFFER = 256 * 1024
    }
}
