package com.godot.game;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.IBinder;

/** Serviço em foreground (specialUse) que mantém o processo vivo em background. */
public class KeepAliveService extends Service {
	private static final String CHANNEL = "l2_online";
	private static final int ID = 7300;

	@Override
	public int onStartCommand(Intent intent, int flags, int startId) {
		String title = (intent == null || intent.getStringExtra("title") == null)
				? "L2 Crossover" : intent.getStringExtra("title");
		String text = (intent == null || intent.getStringExtra("text") == null)
				? "Your character stays online." : intent.getStringExtra("text");

		NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
		if (nm != null && nm.getNotificationChannel(CHANNEL) == null) {
			NotificationChannel ch = new NotificationChannel(CHANNEL, "Online in the game",
					NotificationManager.IMPORTANCE_LOW);
			ch.setDescription("Shown while your character is in the world, so the game stays connected in the background.");
			ch.setShowBadge(false);
			nm.createNotificationChannel(ch);
		}

		Intent open = getPackageManager().getLaunchIntentForPackage(getPackageName());
		if (open != null) {
			open.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP
					| Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED);
		}
		PendingIntent tap = open == null ? null
				: PendingIntent.getActivity(this, 0, open,
						PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);

		Notification.Builder b = new Notification.Builder(this, CHANNEL)
				.setContentTitle(title)
				.setContentText(text)
				.setSmallIcon(getApplicationInfo().icon)
				.setOngoing(true)
				.setShowWhen(false);
		if (tap != null) {
			b.setContentIntent(tap);
		}
		Notification n = b.build();

		if (Build.VERSION.SDK_INT >= 34) {
			startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
		} else {
			startForeground(ID, n);
		}
		return START_STICKY;
	}

	@Override
	public void onTaskRemoved(Intent rootIntent) {
		stopSelf();
		super.onTaskRemoved(rootIntent);
	}

	@Override
	public IBinder onBind(Intent intent) {
		return null;
	}
}
