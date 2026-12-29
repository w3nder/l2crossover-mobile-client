package com.godot.game;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.IBinder;

/** Serviço em foreground (mediaProjection) usado durante o stream de tela. */
public class LiveStreamService extends Service {
	private static final String CHANNEL = "l2_live";
	private static final int ID = 7301;

	@Override
	public int onStartCommand(Intent intent, int flags, int startId) {
		NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
		if (nm != null && nm.getNotificationChannel(CHANNEL) == null) {
			NotificationChannel ch = new NotificationChannel(CHANNEL, "Live streaming",
					NotificationManager.IMPORTANCE_LOW);
			ch.setDescription("Shown while you stream the game live.");
			ch.setShowBadge(false);
			nm.createNotificationChannel(ch);
		}

		Intent open = getPackageManager().getLaunchIntentForPackage(getPackageName());
		if (open != null) {
			open.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP
					| Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED);
		}
		PendingIntent tap = open == null ? null
				: PendingIntent.getActivity(this, 1, open,
						PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);

		Notification.Builder b = new Notification.Builder(this, CHANNEL)
				.setContentTitle("You are live")
				.setContentText("Streaming L2 Crossover. Stop it from the Live Stream window.")
				.setSmallIcon(getApplicationInfo().icon)
				.setOngoing(true)
				.setShowWhen(false);
		if (tap != null) {
			b.setContentIntent(tap);
		}
		Notification n = b.build();

		try {
			startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION);
			LiveStream.onServiceReady(this);
			return START_STICKY;
		} catch (Exception e) {
			stopSelf();
			return START_STICKY;
		}
	}

	@Override
	public void onTaskRemoved(Intent rootIntent) {
		LiveStream.stop();
		stopSelf();
		super.onTaskRemoved(rootIntent);
	}

	@Override
	public IBinder onBind(Intent intent) {
		return null;
	}
}
