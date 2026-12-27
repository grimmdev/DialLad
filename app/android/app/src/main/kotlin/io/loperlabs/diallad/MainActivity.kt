package io.loperlabs.diallad

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    companion object {
        private const val AUDIO_CHANNEL = "io.loperlabs.diallad/audio"
        private const val PICKER_CHANNEL = "io.loperlabs.diallad/picker"
        private const val STORAGE_CHANNEL = "io.loperlabs.diallad/storage"
        private const val SERVICE_CHANNEL = "io.loperlabs.diallad/service"
        private const val PERMS_CHANNEL = "io.loperlabs.diallad/permissions"
        private const val LAUNCHER_CHANNEL = "io.loperlabs.diallad/launcher"
        private const val KEY_ALIAS = "diallad_session_aes256"
        private const val REQ_PICK_FOLDER = 9101
        private const val REQ_NOTIF_PERM = 9102
        private const val REQ_RUNTIME_PERMS = 9103
        private const val SAMPLE_RATE = 8000
        private const val FRAME_BYTES = 320 // 20 ms at 8 kHz mono 16-bit PCM
    }

    private var audioTrack: AudioTrack? = null
    private var mediaPlayer: MediaPlayer? = null
    private var audioRecord: AudioRecord? = null
    private var audioChannel: MethodChannel? = null
    @Volatile private var recordingActive = false
    private var recordThread: Thread? = null
    private var savedAudioMode: Int? = null
    private var pendingFolderResult: MethodChannel.Result? = null
    private var pendingPermResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AUDIO_CHANNEL)
        audioChannel = ch
        ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val captureMic = call.argument<Boolean>("captureMic") ?: true
                        startAudio(captureMic)
                        result.success(null)
                    }
                    "play" -> {
                        val bytes = call.argument<ByteArray>("pcm")
                        if (bytes != null) {
                            val track = audioTrack
                            if (track != null && track.playState == AudioTrack.PLAYSTATE_PLAYING) {
                                track.write(bytes, 0, bytes.size, AudioTrack.WRITE_NON_BLOCKING)
                            }
                        }
                        result.success(null)
                    }
                    "stop" -> {
                        stopAudio()
                        result.success(null)
                    }
                    "setSpeakerphone" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        setSpeakerphone(enabled)
                        result.success(null)
                    }
                    "playFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        playMediaFile(path)
                        result.success(null)
                    }
                    "stopFile" -> {
                        stopMediaFile()
                        result.success(null)
                    }
                    "seekFile" -> {
                        val ms = call.argument<Int>("ms") ?: 0
                        mediaPlayer?.let {
                            try {
                                it.seekTo(ms.coerceAtLeast(0))
                            } catch (_: IllegalStateException) {
                            }
                        }
                        result.success(null)
                    }
                    "getFilePosition" -> {
                        val mp = mediaPlayer
                        val pos = try { mp?.currentPosition ?: 0 } catch (_: IllegalStateException) { 0 }
                        val dur = try { mp?.duration ?: 0 } catch (_: IllegalStateException) { 0 }
                        result.success(mapOf("positionMs" to pos, "durationMs" to dur))
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STORAGE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAppFilesDir" -> result.success(filesDir.absolutePath)
                    "encryptSecret" -> {
                        val plain = call.argument<String>("value") ?: ""
                        try {
                            result.success(encryptAesGcm(plain))
                        } catch (e: Exception) {
                            result.error("ENC_FAIL", e.message, null)
                        }
                    }
                    "decryptSecret" -> {
                        val cipherText = call.argument<String>("value") ?: ""
                        try {
                            result.success(decryptAesGcm(cipherText))
                        } catch (e: Exception) {
                            result.error("DEC_FAIL", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SERVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startForeground" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                REQ_NOTIF_PERM
                            )
                        }
                        val intent = Intent(this, DialLadSipService::class.java).apply {
                            action = DialLadSipService.ACTION_START
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(null)
                    }
                    "stopForeground" -> {
                        val intent = Intent(this, DialLadSipService::class.java).apply {
                            action = DialLadSipService.ACTION_STOP
                        }
                        startService(intent)
                        result.success(null)
                    }
                    "notifyIncomingCall" -> {
                        val caller = call.argument<String>("caller") ?: "Unknown"
                        val intent = Intent(this, DialLadSipService::class.java).apply {
                            action = DialLadSipService.ACTION_INCOMING
                            putExtra(DialLadSipService.EXTRA_CALLER, caller)
                        }
                        startService(intent)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PERMS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getStatus" -> result.success(permissionStatusMap())
                    "requestMissing" -> {
                        val missing = mutableListOf<String>()
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            missing.add(Manifest.permission.RECORD_AUDIO)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            missing.add(Manifest.permission.POST_NOTIFICATIONS)
                        }
                        if (missing.isEmpty()) {
                            result.success(permissionStatusMap())
                        } else {
                            pendingPermResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                missing.toTypedArray(),
                                REQ_RUNTIME_PERMS
                            )
                        }
                    }
                    "requestBatteryUnrestricted" -> {
                        try {
                            val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                data = Uri.parse("package:$packageName")
                            }
                            startActivity(intent)
                        } catch (_: Exception) {
                            val fallback = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                            startActivity(fallback)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LAUNCHER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        try {
                            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PICKER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickFolder" -> {
                        if (pendingFolderResult != null) {
                            result.error("BUSY", "Folder picker already open", null)
                            return@setMethodCallHandler
                        }
                        pendingFolderResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                        }
                        startActivityForResult(intent, REQ_PICK_FOLDER)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun startAudio(captureMic: Boolean) {
        stopAudio()

        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (captureMic) {
            if (savedAudioMode == null) {
                savedAudioMode = am.mode
            }
            am.mode = AudioManager.MODE_IN_COMMUNICATION
        }

        val minBuf = AudioTrack.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(1600)

        val usage = if (captureMic) {
            AudioAttributes.USAGE_VOICE_COMMUNICATION
        } else {
            AudioAttributes.USAGE_MEDIA
        }
        val contentType = if (captureMic) {
            AudioAttributes.CONTENT_TYPE_SPEECH
        } else {
            AudioAttributes.CONTENT_TYPE_SONIFICATION
        }

        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(usage)
                    .setContentType(contentType)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build()
            )
            .setBufferSizeInBytes(minBuf)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()

        track.play()
        audioTrack = track

        if (captureMic &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            startAudioRecord()
        }
    }

    private fun startAudioRecord() {
        val minRecBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(FRAME_BYTES * 4)

        val rec = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minRecBuf
            )
        } catch (_: SecurityException) {
            null
        } ?: return

        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            rec.release()
            return
        }

        audioRecord = rec
        recordingActive = true
        rec.startRecording()
        recordThread = Thread {
            val buf = ByteArray(FRAME_BYTES)
            while (recordingActive) {
                val read = try {
                    rec.read(buf, 0, buf.size)
                } catch (_: Exception) {
                    break
                }
                if (read > 0 && recordingActive) {
                    val frame = if (read == buf.size) buf.copyOf() else buf.copyOf(read)
                    runOnUiThread {
                        if (recordingActive) {
                            audioChannel?.invokeMethod("mic", frame)
                        }
                    }
                }
            }
        }.apply {
            isDaemon = true
            start()
        }
    }

    private fun playMediaFile(path: String) {
        stopMediaFile()
        if (path.isEmpty()) return
        val mp = MediaPlayer().apply {
            setDataSource(path)
            setOnCompletionListener { stopMediaFile() }
            prepare()
            start()
        }
        mediaPlayer = mp
    }

    private fun stopMediaFile() {
        mediaPlayer?.let {
            try {
                if (it.isPlaying) it.stop()
            } catch (_: IllegalStateException) {
            }
            it.release()
        }
        mediaPlayer = null
    }

    private fun stopAudio() {
        stopMediaFile()
        recordingActive = false
        recordThread?.let {
            try {
                it.join(250)
            } catch (_: InterruptedException) {
            }
        }
        recordThread = null
        audioRecord?.let {
            try {
                it.stop()
            } catch (_: IllegalStateException) {
            }
            it.release()
        }
        audioRecord = null

        audioTrack?.let {
            try {
                it.pause()
                it.flush()
                it.stop()
            } catch (_: IllegalStateException) {
            }
            it.release()
        }
        audioTrack = null

        savedAudioMode?.let { prev ->
            try {
                val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    am.clearCommunicationDevice()
                } else {
                    @Suppress("DEPRECATION")
                    am.isSpeakerphoneOn = false
                }
                am.mode = prev
            } catch (_: Exception) {
            }
            savedAudioMode = null
        }
    }

    private fun setSpeakerphone(enabled: Boolean) {
        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (enabled) {
                val speaker = am.availableCommunicationDevices
                    .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                if (speaker != null) {
                    am.setCommunicationDevice(speaker)
                }
            } else {
                am.clearCommunicationDevice()
            }
        } else {
            @Suppress("DEPRECATION")
            am.isSpeakerphoneOn = enabled
        }
    }

    private fun permissionStatusMap(): Map<String, Boolean> {
        val mic = ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        val notif = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
        val pm = getSystemService(POWER_SERVICE) as PowerManager
        val batteryOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            pm.isIgnoringBatteryOptimizations(packageName)
        } else {
            true
        }
        return mapOf(
            "microphone" to mic,
            "notifications" to notif,
            "batteryUnrestricted" to batteryOk
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_RUNTIME_PERMS) {
            val pending = pendingPermResult
            pendingPermResult = null
            pending?.success(permissionStatusMap())
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_PICK_FOLDER) {
            val pending = pendingFolderResult
            pendingFolderResult = null
            if (resultCode == Activity.RESULT_OK && data?.data != null) {
                val uri: Uri = data.data!!
                try {
                    contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    )
                } catch (_: SecurityException) {
                }
                pending?.success(uri.toString())
            } else {
                pending?.success(null)
            }
        }
    }

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = ks.getKey(KEY_ALIAS, null) as? SecretKey
        if (existing != null) return existing
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    private fun encryptAesGcm(plainText: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val iv = cipher.iv
        val encrypted = cipher.doFinal(plainText.toByteArray(Charsets.UTF_8))
        val ivB64 = Base64.encodeToString(iv, Base64.NO_WRAP)
        val ctB64 = Base64.encodeToString(encrypted, Base64.NO_WRAP)
        return "v1:gcm:$ivB64:$ctB64"
    }

    private fun decryptAesGcm(encoded: String): String {
        val parts = encoded.split(":")
        if (parts.size != 4 || parts[0] != "v1" || parts[1] != "gcm") {
            throw IllegalArgumentException("Unsupported encrypted payload format")
        }
        val iv = Base64.decode(parts[2], Base64.NO_WRAP)
        val ct = Base64.decode(parts[3], Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(128, iv))
        return String(cipher.doFinal(ct), Charsets.UTF_8)
    }

    override fun onDestroy() {
        stopAudio()
        super.onDestroy()
    }
}
