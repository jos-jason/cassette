package Babymechanical.cassette

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var pendingPermission: MethodChannel.Result? = null

    /// The same "cassette/files" channel as iOS and macOS
    /// (lib/platform/native_files.dart). Android only needs one call:
    /// permission to read audio and cover images from a chosen folder,
    /// which file paths can't reach without it.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cassette/files").setMethodCallHandler { call, result ->
            when (call.method) {
                "requestMediaAccess" -> requestMediaAccess(result)
                else -> result.notImplemented()
            }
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
    }
}
