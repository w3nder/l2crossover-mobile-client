package com.godot.game;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaFormat;
import android.media.projection.MediaProjection;
import android.media.projection.MediaProjectionManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.DisplayMetrics;
import android.util.Log;
import android.view.Surface;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.util.ArrayList;

/**
 * Captura a tela via MediaProjection, codifica H.264 (MediaCodec, entrada por
 * Surface) e Opus, e envia por RTP ({@link RtpSender}). Controlado do GDScript
 * (stream_native.gd) por JavaClassWrapper: requestPermission -> start -> status
 * -> stop; pushAudio recebe o mix do jogo. Reconstruído do cliente original.
 */
public final class LiveStream {
	static final int REQUEST_CODE = 19506;
	private static final String TAG = "L2LiveStream";

	private static volatile String state = "idle";
	private static volatile String error = "";
	private static volatile boolean running = false;
	private static volatile long frames = 0;

	private static MediaProjection projection;
	private static VirtualDisplay display;
	private static MediaCodec videoCodec;
	private static MediaCodec audioCodec;
	private static Thread videoThread;
	private static Thread audioThread;
	private static RtpSender rtp;

	private static String ip;
	private static int rtpPort, rtcpPort;
	private static int videoSsrc, videoPt, audioSsrc, audioPt;
	private static int fps, kbps;

	private static int resultCode;
	private static Intent resultData;

	private static long videoBaseUs = -1;
	private static byte[] sps, pps;

	private static final Object audioLock = new Object();
	private static float resamplePos = 0f;
	private static long audioSamples = 0;
	private static final float[] lastFrame = new float[2];

	private LiveStream() {
	}

	private static Activity activity() {
		return KeepAlive.activity;
	}

	public static boolean isSupported() {
		return true;
	}

	public static boolean audioSupported() {
		return true;
	}

	public static void requestPermission() {
		final Activity a = activity();
		if (a == null) {
			fail("no activity");
			return;
		}
		state = "asking";
		error = "";
		a.runOnUiThread(() -> {
			try {
				MediaProjectionManager mpm = (MediaProjectionManager) a.getSystemService(Context.MEDIA_PROJECTION_SERVICE);
				a.startActivityForResult(mpm.createScreenCaptureIntent(), REQUEST_CODE);
			} catch (Exception e) {
				fail("capture prompt failed: " + e.getMessage());
			}
		});
	}

	static void onActivityResult(int requestCode, int code, Intent data) {
		if (requestCode != REQUEST_CODE) {
			return;
		}
		if (code == Activity.RESULT_OK && data != null) {
			resultCode = code;
			resultData = data;
			state = "granted";
		} else {
			state = "denied";
			error = "screen capture was not allowed";
		}
	}

	public static void start(String serverIp, int port, int rtcp, int vSsrc, int vPt,
			int aSsrc, int aPt, int frameRate, int bitrateKbps) {
		if (!"granted".equals(state) || resultData == null) {
			fail("screen capture not allowed yet");
			return;
		}
		ip = serverIp;
		rtpPort = port;
		rtcpPort = rtcp;
		videoSsrc = vSsrc;
		videoPt = vPt;
		audioSsrc = audioSupported() ? aSsrc : 0;
		audioPt = aPt;
		fps = Math.max(10, Math.min(60, frameRate));
		kbps = Math.max(500, Math.min(8000, bitrateKbps));
		state = "starting";
		frames = 0;

		Activity a = activity();
		if (a == null) {
			fail("no activity");
			return;
		}
		try {
			a.startForegroundService(new Intent(a, LiveStreamService.class));
		} catch (Exception e) {
			fail("service failed: " + e.getMessage());
		}
	}

	static void onServiceReady(final Context ctx) {
		new Handler(Looper.getMainLooper()).post(() -> {
			try {
				begin(ctx);
			} catch (Exception e) {
				Log.e(TAG, "start failed", e);
				fail("start failed: " + e.getMessage());
			}
		});
	}

	private static void begin(Context ctx) throws Exception {
		MediaProjectionManager mpm = (MediaProjectionManager) ctx.getSystemService(Context.MEDIA_PROJECTION_SERVICE);
		projection = mpm.getMediaProjection(resultCode, resultData);
		resultData = null;
		if (projection == null) {
			throw new IllegalStateException("no projection");
		}
		projection.registerCallback(new MediaProjection.Callback() {
			@Override
			public void onStop() {
				if (running) {
					fail("screen capture was stopped");
				}
			}
		}, new Handler(Looper.getMainLooper()));

		DisplayMetrics dm = ctx.getResources().getDisplayMetrics();
		int sw = Math.max(dm.widthPixels, dm.heightPixels);
		int sh = Math.min(dm.widthPixels, dm.heightPixels);
		int h = Math.min(720, sh);
		int w = (Math.round((sw * (float) h) / sh) / 16) * 16;
		h = (h / 16) * 16;

		rtp = new RtpSender(ip, rtpPort, rtcpPort, videoSsrc, videoPt, audioSsrc, audioPt,
				LiveStream::requestKeyframe);

		MediaFormat vf = MediaFormat.createVideoFormat("video/avc", w, h);
		vf.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface);
		vf.setInteger(MediaFormat.KEY_BIT_RATE, kbps * 1000);
		vf.setInteger(MediaFormat.KEY_FRAME_RATE, fps);
		vf.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2);
		vf.setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline);
		vf.setInteger(MediaFormat.KEY_LEVEL, MediaCodecInfo.CodecProfileLevel.AVCLevel31);
		vf.setLong("repeat-previous-frame-after", 1000000L / fps);
		vf.setInteger("prepend-sps-pps-to-idr-frames", 1);

		videoCodec = MediaCodec.createEncoderByType("video/avc");
		videoCodec.configure(vf, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
		Surface input = videoCodec.createInputSurface();
		videoCodec.start();
		display = projection.createVirtualDisplay("l2-live", w, h, dm.densityDpi,
				DisplayManager.VIRTUAL_DISPLAY_FLAG_PUBLIC, input, null, null);

		if (audioSsrc != 0) {
			MediaFormat af = MediaFormat.createAudioFormat("audio/opus", 48000, 2);
			af.setInteger(MediaFormat.KEY_BIT_RATE, 96000);
			audioCodec = MediaCodec.createEncoderByType("audio/opus");
			audioCodec.configure(af, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
			audioCodec.start();
			audioSamples = 0;
			audioThread = new Thread(LiveStream::audioLoop, "l2-opus");
		}

		running = true;
		videoBaseUs = -1;
		sps = null;
		pps = null;
		videoThread = new Thread(LiveStream::videoLoop, "l2-h264");
		videoThread.start();
		if (audioThread != null) {
			audioThread.start();
		}
		state = "live";
		Log.i(TAG, "live " + w + "x" + h + " @" + fps + " " + kbps + "kbps audio=" + (audioSsrc != 0));
	}

	private static void requestKeyframe() {
		MediaCodec c = videoCodec;
		if (c != null) {
			try {
				Bundle b = new Bundle();
				b.putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0);
				c.setParameters(b);
			} catch (Exception e) {
				// ignore
			}
		}
	}

	private static void videoLoop() {
		MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
		MediaCodec c;
		while (running && (c = videoCodec) != null) {
			try {
				int idx = c.dequeueOutputBuffer(info, 100000L);
				if (idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
					MediaFormat f = c.getOutputFormat();
					sps = stripStartCode(f.getByteBuffer("csd-0"));
					pps = stripStartCode(f.getByteBuffer("csd-1"));
				} else if (idx < 0) {
					continue;
				} else {
					try {
						ByteBuffer out = c.getOutputBuffer(idx);
						if (out != null && info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
							byte[] data = new byte[info.size];
							out.position(info.offset);
							out.get(data, 0, info.size);
							if (videoBaseUs < 0) {
								videoBaseUs = info.presentationTimeUs;
							}
							long ts = (((info.presentationTimeUs - videoBaseUs) * 90) / 1000) & 0xFFFFFFFFL;
							boolean key = (info.flags & MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0;
							sendAccessUnit(data, ts, key);
							frames++;
						}
					} catch (Exception e) {
						Log.w(TAG, "video packet failed", e);
					}
					try {
						c.releaseOutputBuffer(idx, false);
					} catch (Exception e) {
						return;
					}
				}
			} catch (Exception e) {
				return;
			}
		}
	}

	private static void sendAccessUnit(byte[] d, long ts, boolean key) {
		RtpSender r = rtp;
		if (r == null) {
			return;
		}
		// Divide o access unit em NALs (Annex-B: separadores 00 00 01 / 00 00 00 01).
		ArrayList<int[]> nals = new ArrayList<>(); // {offset, length}
		int i = 0;
		int start = -1;
		while (i + 3 <= d.length) {
			int sc = 0;
			if (d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 1) {
				sc = 3;
			} else if (i + 4 <= d.length && d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 0 && d[i + 3] == 1) {
				sc = 4;
			}
			if (sc > 0) {
				if (start >= 0) {
					nals.add(new int[] { start, i - start });
				}
				i += sc;
				start = i;
			} else {
				i++;
			}
		}
		if (start < 0) {
			nals.add(new int[] { 0, d.length });
		} else {
			nals.add(new int[] { start, d.length - start });
		}

		// Já traz SPS no access unit?
		boolean hasSps = false;
		for (int[] n : nals) {
			if (n[1] > 0 && (d[n[0]] & 0x1F) == 7) {
				hasSps = true;
				break;
			}
		}
		if (key && !hasSps && sps != null && pps != null) {
			r.sendNal(sps, 0, sps.length, ts, false);
			r.sendNal(pps, 0, pps.length, ts, false);
		}
		for (int k = 0; k < nals.size(); k++) {
			int[] n = nals.get(k);
			r.sendNal(d, n[0], n[1], ts, k == nals.size() - 1);
		}
	}

	private static byte[] stripStartCode(ByteBuffer b) {
		if (b == null) {
			return null;
		}
		byte[] a = new byte[b.remaining()];
		b.duplicate().get(a);
		int s = 0;
		if (a.length > 4 && a[0] == 0 && a[1] == 0 && a[2] == 0 && a[3] == 1) {
			s = 4;
		} else if (a.length > 3 && a[0] == 0 && a[1] == 0 && a[2] == 1) {
			s = 3;
		}
		byte[] o = new byte[a.length - s];
		System.arraycopy(a, s, o, 0, o.length);
		return o;
	}

	/** Recebe o mix do jogo (float32 intercalado estéreo) e alimenta o Opus a 48 kHz. */
	public static void pushAudio(byte[] f32, int mixRate) {
		MediaCodec c = audioCodec;
		if (!running || c == null || f32 == null || f32.length < 8) {
			return;
		}
		FloatBuffer fb = ByteBuffer.wrap(f32).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer();
		int inFrames = fb.remaining() / 2;
		if (inFrames <= 0) {
			return;
		}
		float step = mixRate / 48000.0f;
		ByteArrayOutputStream pcm = new ByteArrayOutputStream(inFrames * 5);
		synchronized (audioLock) {
			while (resamplePos < inFrames) {
				int i0 = (int) resamplePos;
				float t = resamplePos - i0;
				for (int ch = 0; ch < 2; ch++) {
					float a = (i0 == 0 && t == 0f) ? fb.get(ch)
							: (i0 == 0 ? lastFrame[ch] : fb.get((i0 - 1) * 2 + ch));
					float bNext = i0 < inFrames ? fb.get(i0 * 2 + ch) : a;
					float v = a + (bNext - a) * t;
					short s = (short) (32767.0f * Math.max(-1.0f, Math.min(1.0f, v)));
					pcm.write(s & 0xFF);
					pcm.write((s >> 8) & 0xFF);
				}
				resamplePos += step;
			}
			resamplePos -= inFrames;
			lastFrame[0] = fb.get((inFrames - 1) * 2);
			lastFrame[1] = fb.get((inFrames - 1) * 2 + 1);

			byte[] bytes = pcm.toByteArray();
			int off = 0;
			while (off < bytes.length) {
				try {
					int idx = c.dequeueInputBuffer(10000L);
					if (idx < 0) {
						return;
					}
					ByteBuffer in = c.getInputBuffer(idx);
					int n = Math.min(in.capacity(), bytes.length - off) & ~3;
					if (n == 0) {
						c.queueInputBuffer(idx, 0, 0, 0, 0);
						return;
					}
					in.clear();
					in.put(bytes, off, n);
					long us = (audioSamples * 1000000L) / 48000L;
					c.queueInputBuffer(idx, 0, n, us, 0);
					audioSamples += n / 4;
					off += n;
				} catch (Exception e) {
					return;
				}
			}
		}
	}

	private static void audioLoop() {
		MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
		MediaCodec c;
		while (running && (c = audioCodec) != null) {
			try {
				int idx = c.dequeueOutputBuffer(info, 100000L);
				if (idx >= 0) {
					try {
						ByteBuffer out = c.getOutputBuffer(idx);
						if (out != null && info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
							byte[] data = new byte[info.size];
							out.position(info.offset);
							out.get(data, 0, info.size);
							long ts = ((info.presentationTimeUs * 48) / 1000) & 0xFFFFFFFFL;
							RtpSender r = rtp;
							if (r != null) {
								r.sendAudio(data, 0, data.length, ts);
							}
						}
						c.releaseOutputBuffer(idx, false);
					} catch (Exception e) {
						return;
					}
				}
			} catch (Exception e) {
				return;
			}
		}
	}

	private static void fail(String msg) {
		error = msg;
		state = "error";
		Log.w(TAG, msg);
		stopInternal();
	}

	public static void stop() {
		stopInternal();
		state = "idle";
		error = "";
	}

	private static synchronized void stopInternal() {
		running = false;
		try {
			if (display != null) {
				display.release();
			}
		} catch (Exception e) {
			// ignore
		}
		display = null;
		for (MediaCodec c : new MediaCodec[] { videoCodec, audioCodec }) {
			if (c != null) {
				try {
					c.stop();
				} catch (Exception e) {
					// ignore
				}
				try {
					c.release();
				} catch (Exception e) {
					// ignore
				}
			}
		}
		videoCodec = null;
		audioCodec = null;
		audioThread = null;
		videoThread = null;
		try {
			if (projection != null) {
				projection.stop();
			}
		} catch (Exception e) {
			// ignore
		}
		projection = null;
		if (rtp != null) {
			rtp.close();
			rtp = null;
		}
		Activity a = activity();
		if (a != null) {
			try {
				a.stopService(new Intent(a, LiveStreamService.class));
			} catch (Exception e) {
				// ignore
			}
		}
	}

	public static String status() {
		RtpSender r = rtp;
		return "{\"state\":\"" + state + "\",\"err\":\"" + error.replace("\\", "/").replace("\"", "'")
				+ "\",\"frames\":" + frames + ",\"audio\":" + (audioCodec != null)
				+ ",\"packets\":" + (r == null ? 0 : r.packets)
				+ ",\"nacks\":" + (r == null ? 0 : r.nacks)
				+ ",\"plis\":" + (r == null ? 0 : r.plis) + "}";
	}
}
