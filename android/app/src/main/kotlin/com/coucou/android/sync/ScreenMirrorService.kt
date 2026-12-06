package com.coucou.android.sync

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.Base64
import androidx.core.app.NotificationCompat
import com.coucou.android.MainActivity
import com.coucou.android.R
import com.coucou.android.app.CoucouApp
import com.coucou.android.link.Protocol
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicInteger

/**
 * Foreground MediaProjection service that streams adaptive JPEG frames over the existing
 * encrypted AndroidLink TLS channel so Mac can monitor and control the phone screen.
 */
class ScreenMirrorService : Service() {
    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var captureThread: HandlerThread? = null
    private var captureHandler: Handler? = null
    private val frameSeq = AtomicInteger(0)
    @Volatile private var lastSentMs = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopMirror()
            stopSelf()
            return START_NOT_STICKY
        }

        val resultCode = intent?.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED) ?: Activity.RESULT_CANCELED
        val data: Intent? = if (Build.VERSION.SDK_INT >= 33) {
            intent?.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent?.getParcelableExtra(EXTRA_RESULT_DATA)
        }
        val maxWidth = (intent?.getIntExtra(EXTRA_MAX_WIDTH, 440) ?: 440).coerceIn(240, 720)
        val quality = (intent?.getIntExtra(EXTRA_QUALITY, 55) ?: 55).coerceIn(25, 80)
        val fps = (intent?.getIntExtra(EXTRA_FPS, 10) ?: 10).coerceIn(2, 15)

        if (resultCode != Activity.RESULT_OK || data == null) {
            stopSelf()
            return START_NOT_STICKY
        }

        val notif = buildNotification()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTIF_ID, notif)
        }

        startMirror(resultCode, data, maxWidth, quality, fps)
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopMirror()
        super.onDestroy()
    }

    private fun startMirror(resultCode: Int, data: Intent, maxWidth: Int, startQuality: Int, fps: Int) {
        stopMirror()
        val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager ?: run {
            stopSelf(); return
        }
        val mp = mgr.getMediaProjection(resultCode, data) ?: run {
            stopSelf(); return
        }
        projection = mp

        val dm = resources.displayMetrics
        val srcW = dm.widthPixels.coerceAtLeast(360)
        val srcH = dm.heightPixels.coerceAtLeast(640)
        val scale = maxWidth.toFloat() / srcW.toFloat()
        val outW = ((srcW * scale).toInt().coerceIn(240, maxWidth) / 2) * 2
        val outH = ((srcH * scale).toInt().coerceIn(320, 1280) / 2) * 2
        val dpi = (dm.densityDpi * scale).toInt().coerceAtLeast(120)

        val thread = HandlerThread("coucou-screen-mirror").apply { start() }
        val handler = Handler(thread.looper)
        captureThread = thread
        captureHandler = handler

        mp.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                stopMirror()
                stopSelf()
            }
        }, handler)

        val reader = ImageReader.newInstance(outW, outH, PixelFormat.RGBA_8888, 2)
        imageReader = reader
        val minIntervalMs = (1000L / fps.coerceAtLeast(2))
        val syncHub = (application as? CoucouApp)?.model?.syncHub

        reader.setOnImageAvailableListener({ r ->
            val img = r.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                val now = System.currentTimeMillis()
                if (now - lastSentMs < minIntervalMs) return@setOnImageAvailableListener
                lastSentMs = now

                val plane = img.planes[0]
                val buffer = plane.buffer
                val pixelStride = plane.pixelStride
                val rowStride = plane.rowStride
                val rowPadding = rowStride - pixelStride * outW
                val paddedW = outW + rowPadding / pixelStride
                val rawBmp = Bitmap.createBitmap(paddedW, outH, Bitmap.Config.ARGB_8888)
                rawBmp.copyPixelsFromBuffer(buffer)
                val cropped = if (paddedW == outW) rawBmp else Bitmap.createBitmap(rawBmp, 0, 0, outW, outH)
                if (cropped !== rawBmp) rawBmp.recycle()

                val b64 = encodeAdaptiveJpeg(cropped, startQuality)
                cropped.recycle()
                if (b64 != null) {
                    syncHub?.sendScreenFrame(frameSeq.incrementAndGet(), outW, outH, b64)
                }
            } catch (_: Throwable) {
                // Skip individual frame errors cleanly.
            } finally {
                img.close()
            }
        }, handler)

        virtualDisplay = mp.createVirtualDisplay(
            "CoucouScreenMirror",
            outW,
            outH,
            dpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            reader.surface,
            null,
            handler,
        )

        isRunning = true
        lastWidth = outW
        lastHeight = outH
        syncHub?.setScreenMirrorState(true, outW, outH, null)
    }

    private fun encodeAdaptiveJpeg(bitmap: Bitmap, initialQuality: Int): String? {
        var q = initialQuality
        val out = ByteArrayOutputStream()
        while (q >= 22) {
            out.reset()
            bitmap.compress(Bitmap.CompressFormat.JPEG, q, out)
            val b64 = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
            if (b64.length <= Protocol.MAX_SCREEN_FRAME_BASE64 - 2048) return b64
            q -= 12
        }
        return null
    }

    private fun stopMirror() {
        val wasRunning = isRunning
        isRunning = false
        runCatching { virtualDisplay?.release() }
        virtualDisplay = null
        runCatching { imageReader?.close() }
        imageReader = null
        runCatching { projection?.stop() }
        projection = null
        captureThread?.quitSafely()
        captureThread = null
        captureHandler = null
        if (wasRunning) {
            (application as? CoucouApp)?.model?.syncHub?.setScreenMirrorState(false, 0, 0, null)
        }
    }

    private fun buildNotification(): android.app.Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL_ID, "Screen Mirroring", NotificationManager.IMPORTANCE_LOW))
        }
        val stopIntent = Intent(this, ScreenMirrorService::class.java).setAction(ACTION_STOP)
        val stopPi = PendingIntent.getService(this, 1, stopIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val openPi = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Sharing screen to Mac")
            .setContentText("Coucou LAN Screen Monitor is active")
            .setOngoing(true)
            .setContentIntent(openPi)
            .addAction(0, "Stop", stopPi)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "coucou_screen_mirror"
        private const val NOTIF_ID = 7901
        private const val ACTION_STOP = "com.coucou.android.sync.STOP_MIRROR"
        private const val EXTRA_RESULT_CODE = "result_code"
        private const val EXTRA_RESULT_DATA = "result_data"
        private const val EXTRA_MAX_WIDTH = "max_width"
        private const val EXTRA_QUALITY = "quality"
        private const val EXTRA_FPS = "fps"

        @Volatile var isRunning = false
        @Volatile var lastWidth = 0
        @Volatile var lastHeight = 0

        fun start(context: Context, resultCode: Int, data: Intent, maxWidth: Int = 440, quality: Int = 55, fps: Int = 10) {
            val intent = Intent(context, ScreenMirrorService::class.java).apply {
                putExtra(EXTRA_RESULT_CODE, resultCode)
                putExtra(EXTRA_RESULT_DATA, data)
                putExtra(EXTRA_MAX_WIDTH, maxWidth)
                putExtra(EXTRA_QUALITY, quality)
                putExtra(EXTRA_FPS, fps)
            }
            if (Build.VERSION.SDK_INT >= 26) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            runCatching { context.stopService(Intent(context, ScreenMirrorService::class.java)) }
        }
    }
}
