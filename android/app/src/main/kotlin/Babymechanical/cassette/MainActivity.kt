package Babymechanical.cassette

import android.Manifest
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : AudioServiceActivity() {
    private var pendingPermission: MethodChannel.Result? = null
    private var pendingFolder: MethodChannel.Result? = null
    private val saf by lazy { SafFolder(this) }
    // The system's document providers can be slow (a cloud app): never on the main thread.
    private val io = Executors.newSingleThreadExecutor()

    /// The same "cassette/files" channel as iOS and macOS
    /// (lib/platform/native_files.dart). Android needs two things: permission
    /// to read audio and cover images from a chosen folder, which file paths
    /// can't reach without it, and the sync folder, which is picked with the
    /// system's folder picker and has no path (`saf*`, see SafFolder.kt).
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cassette/files").setMethodCallHandler { call, result ->
            when (call.method) {
                "setAppIcon" -> {
                    setAppIcon(call.argument<String>("name")!!)
                    result.success(null)
                }
                "requestMediaAccess" -> requestMediaAccess(result)
                "pickSyncFolder" -> pickSyncFolder(result)
                "safRelease" -> { saf.release(call.argument<String>("uri")!!); result.success(null) }
                "safRootExists", "safList", "safExists", "safSize", "safRead", "safAppend", "safRename", "safDelete" ->
                    runSaf(call, result)
                else -> result.notImplemented()
            }
        }
    }

    /// Swaps which launcher alias (AndroidManifest.xml) is on. The new one
    /// goes on first, so the app is never without a launcher entry.
    private fun setAppIcon(name: String) {
        val names = listOf("Original", "Watercolor", "Round")
        val chosen = names.firstOrNull { it.equals(name, ignoreCase = true) } ?: "Original"
        for (n in listOf(chosen) + (names - chosen)) {
            packageManager.setComponentEnabledSetting(
                ComponentName(this, "${MainActivity::class.java.`package`!!.name}.Icon$n"),
                if (n == chosen) PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                else PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                PackageManager.DONT_KILL_APP,
            )
        }
    }

    private fun runSaf(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        val uri = call.argument<String>("uri")!!
        io.execute {
            try {
                val value: Any? = when (call.method) {
                    "safRootExists" -> saf.rootExists(uri)
                    "safList" -> saf.list(uri, call.argument<String>("path")!!)
                    "safExists" -> saf.exists(uri, call.argument<String>("path")!!)
                    "safSize" -> saf.size(uri, call.argument<String>("path")!!)
                    "safRead" -> saf.read(
                        uri, call.argument<String>("path")!!,
                        call.argument<Number>("from")!!.toLong(), call.argument<Number>("to")!!.toLong(),
                    )
                    "safAppend" -> saf.append(uri, call.argument<String>("path")!!, call.argument<ByteArray>("bytes")!!)
                    "safRename" -> saf.rename(uri, call.argument<String>("from")!!, call.argument<String>("to")!!)
                    "safDelete" -> saf.delete(uri, call.argument<String>("path")!!)
                    else -> null
                }
                // Calls that return nothing come back as Unit, which the channel can't carry.
                val answer = if (value is Unit) null else value
                runOnUiThread { result.success(answer) }
            } catch (e: Exception) {
                runOnUiThread { result.error("saf", e.message ?: e.toString(), null) }
            }
        }
    }

    /// The system's folder picker, with permission that lasts across restarts.
    private fun pickSyncFolder(result: MethodChannel.Result) {
        if (pendingFolder != null) return result.error("busy", "A picker is already open", null)
        pendingFolder = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
        )
        startActivityForResult(intent, REQUEST_FOLDER)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_FOLDER) return
        val result = pendingFolder ?: return
        pendingFolder = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) return result.success(null)
        try {
            contentResolver.takePersistableUriPermission(
                uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
        } catch (e: Exception) {
            return result.error("permission", e.message ?: "The folder can't be kept", null)
        }
        io.execute {
            val name = try { saf.displayName(uri.toString()) } catch (e: Exception) { null }
            runOnUiThread { result.success(mapOf("path" to uri.toString(), "name" to (name ?: "Sync folder"), "bookmark" to uri.toString())) }
        }
    }

    private fun mediaPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU)
            arrayOf(Manifest.permission.READ_MEDIA_AUDIO, Manifest.permission.READ_MEDIA_IMAGES)
        else
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)

    private fun requestMediaAccess(result: MethodChannel.Result) {
        val missing = mediaPermissions().filter {
            ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) return result.success(true)
        if (pendingPermission != null) return result.error("busy", "already asking", null)
        pendingPermission = result
        ActivityCompat.requestPermissions(this, missing.toTypedArray(), REQUEST_MEDIA)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_MEDIA) return
        // Audio is what matters; covers are a bonus.
        val audio = permissions.indexOfFirst {
            it == Manifest.permission.READ_MEDIA_AUDIO || it == Manifest.permission.READ_EXTERNAL_STORAGE
        }
        val granted = audio < 0 || grantResults.getOrNull(audio) == PackageManager.PERMISSION_GRANTED
        pendingPermission?.success(granted)
        pendingPermission = null
    }

    companion object {
        private const val REQUEST_MEDIA = 7101
        private const val REQUEST_FOLDER = 7102
    }
}
