package com.godot.game;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.util.Log;

/**
 * Mantém o personagem online quando o app vai para segundo plano: sobe um
 * serviço em foreground com uma notificação. Chamado do GDScript (keep_alive.gd)
 * via JavaClassWrapper. Sem este serviço o Android mata a conexão em background.
 */
public class KeepAlive {
	static volatile Activity activity;
	private static boolean askedNotify = false;

	public static void start(final String title, final String text) {
		final Activity a = activity;
		if (a == null) {
			return;
		}
		a.runOnUiThread(() -> {
			try {
				if (Build.VERSION.SDK_INT >= 33 && !askedNotify
						&& a.checkSelfPermission("android.permission.POST_NOTIFICATIONS") != 0) {
					askedNotify = true;
					a.requestPermissions(new String[] { "android.permission.POST_NOTIFICATIONS" }, 7301);
				}
				Intent i = new Intent(a, KeepAliveService.class);
				i.putExtra("title", title);
				i.putExtra("text", text);
				a.startForegroundService(i);
			} catch (Throwable t) {
				Log.w("L2KeepAlive", "start failed", t);
			}
		});
	}

	public static void stop() {
		final Context c = activity;
		if (c == null) {
			return;
		}
		try {
			c.stopService(new Intent(c, KeepAliveService.class));
		} catch (Throwable t) {
			Log.w("L2KeepAlive", "stop failed", t);
		}
	}
}
