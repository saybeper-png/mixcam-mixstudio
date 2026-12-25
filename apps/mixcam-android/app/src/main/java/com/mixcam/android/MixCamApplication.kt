package com.mixcam.android

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build

class MixCamApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_CAPTURE,
                "MixCam Фоновая съёмка",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Постоянное уведомление для стабильной работы камеры в эфире."
            }
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    companion object {
        const val CHANNEL_CAPTURE = "mixcam_capture_channel"
    }
}
