package com.godot.game;

import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.InetAddress;
import java.net.SocketTimeoutException;
import java.util.Random;

/**
 * Envio RTP de H.264 (RFC 6184) e Opus por UDP, com retransmissão a pedido
 * (NACK / RTCP Generic NACK) e resposta a PLI (pedido de keyframe). Mantém um
 * histórico de pacotes por SSRC para reenviar os que o servidor pedir.
 */
final class RtpSender {
	private static final int HISTORY = 1024;
	private static final int MTU = 1200;

	interface KeyframeRequest {
		void onKeyframeRequested();
	}

	private final class Stream {
		final int ssrc;
		final int pt;
		int seq;
		int histPos;
		final byte[][] hist = new byte[HISTORY][];
		final int[] histSeq = new int[HISTORY];

		Stream(int ssrc, int pt, Random r) {
			this.ssrc = ssrc;
			this.pt = pt;
			this.seq = r.nextInt(30000) + 1000;
		}

		synchronized void send(byte[] payload, int off, int len, long ts, boolean marker, byte[] prefix) {
			int pre = prefix == null ? 0 : prefix.length;
			byte[] p = new byte[pre + 12 + len];
			p[0] = (byte) 0x80;
			p[1] = (byte) ((marker ? 0x80 : 0) | (pt & 0x7F));
			p[2] = (byte) (seq >> 8);
			p[3] = (byte) seq;
			p[4] = (byte) (ts >> 24);
			p[5] = (byte) (ts >> 16);
			p[6] = (byte) (ts >> 8);
			p[7] = (byte) ts;
			p[8] = (byte) (ssrc >> 24);
			p[9] = (byte) (ssrc >> 16);
			p[10] = (byte) (ssrc >> 8);
			p[11] = (byte) ssrc;
			if (pre > 0) {
				System.arraycopy(prefix, 0, p, 12, pre);
			}
			System.arraycopy(payload, off, p, pre + 12, len);
			hist[histPos] = p;
			histSeq[histPos] = seq & 0xFFFF;
			histPos = (histPos + 1) % HISTORY;
			seq = (seq + 1) & 0xFFFF;
			emit(p);
		}

		synchronized void retransmit(int s) {
			for (int i = 0; i < HISTORY; i++) {
				if (hist[i] != null && histSeq[i] == s) {
					emit(hist[i]);
					return;
				}
			}
		}
	}

	private final DatagramSocket socket = new DatagramSocket();
	private final InetAddress host;
	private final int rtpPort;
	private final int rtcpPort;
	private final Stream video;
	private final Stream audio;
	private final KeyframeRequest keyframe;
	private volatile boolean running = true;
	private Thread rtcpThread;

	volatile long packets;
	volatile long nacks;
	volatile long plis;

	RtpSender(String ip, int rtpPort, int rtcpPort, int videoSsrc, int videoPt,
			int audioSsrc, int audioPt, KeyframeRequest keyframe) throws Exception {
		socket.setSoTimeout(500);
		this.host = InetAddress.getByName(ip);
		this.rtpPort = rtpPort;
		this.rtcpPort = rtcpPort;
		Random r = new Random();
		this.video = new Stream(videoSsrc, videoPt, r);
		this.audio = audioSsrc != 0 ? new Stream(audioSsrc, audioPt, r) : null;
		this.keyframe = keyframe;
		this.rtcpThread = new Thread(this::rtcpLoop, "l2-rtcp");
		this.rtcpThread.start();
	}

	private void emit(byte[] p) {
		try {
			socket.send(new DatagramPacket(p, p.length, host, rtpPort));
			packets++;
		} catch (Exception e) {
			// best effort
		}
	}

	void sendNal(byte[] nal, int off, int len, long ts90k, boolean last) {
		if (len <= 0) {
			return;
		}
		if (len <= MTU) {
			video.send(nal, off, len, ts90k, last, null);
			return;
		}
		// FU-A fragmentation (RFC 6184)
		int hdr = nal[off] & 0xFF;
		int type = hdr & 0x1F;
		int pos = off + 1;
		int end = off + len;
		boolean first = true;
		while (pos < end) {
			int chunk = Math.min(MTU - 2, end - pos);
			boolean lastChunk = pos + chunk >= end;
			byte[] fu = new byte[] {
					(byte) ((hdr & 0xE0) | 28),
					(byte) ((first ? 0x80 : 0) | (lastChunk ? 0x40 : 0) | type)
			};
			video.send(nal, pos, chunk, ts90k, last && lastChunk, fu);
			pos += chunk;
			first = false;
		}
	}

	void sendAudio(byte[] data, int off, int len, long ts48k) {
		if (audio != null && len > 0 && len <= 1400) {
			audio.send(data, off, len, ts48k, false, null);
		}
	}

	private void rtcpLoop() {
		byte[] buf = new byte[1500];
		long lastRr = 0;
		while (running) {
			long now = System.currentTimeMillis();
			if (now - lastRr >= 2000) {
				lastRr = now;
				sendRr(video.ssrc);
			}
			try {
				DatagramPacket in = new DatagramPacket(buf, buf.length);
				socket.receive(in);
				parseRtcp(buf, in.getLength());
			} catch (SocketTimeoutException e) {
				// normal
			} catch (Exception e) {
				if (!running) {
					return;
				}
			}
		}
	}

	private void sendRr(int ssrc) {
		byte[] rr = new byte[] { (byte) 0x80, (byte) 0xC9, 0, 1,
				(byte) (ssrc >> 24), (byte) (ssrc >> 16), (byte) (ssrc >> 8), (byte) ssrc };
		try {
			socket.send(new DatagramPacket(rr, rr.length, host, rtcpPort));
		} catch (Exception e) {
			// best effort
		}
	}

	private void parseRtcp(byte[] b, int r) {
		int off = 0;
		while (off + 4 <= r) {
			int ptype = b[off + 1] & 0xFF;
			int fmt = b[off] & 0x1F;
			int len = ((((b[off + 2] & 0xFF) << 8) | (b[off + 3] & 0xFF)) + 1) * 4;
			if (len < 4 || off + len > r) {
				return;
			}
			if (ptype == 205 && fmt == 1 && len >= 12) {
				// RTPFB Generic NACK
				int media = ((b[off + 8] & 0xFF) << 24) | ((b[off + 9] & 0xFF) << 16)
						| ((b[off + 10] & 0xFF) << 8) | (b[off + 11] & 0xFF);
				Stream tgt = (audio != null && media == audio.ssrc) ? audio : video;
				nacks++;
				for (int i = off + 12; i + 4 <= off + len; i += 4) {
					int pid = ((b[i] & 0xFF) << 8) | (b[i + 1] & 0xFF);
					int blp = ((b[i + 2] & 0xFF) << 8) | (b[i + 3] & 0xFF);
					tgt.retransmit(pid);
					for (int k = 0; k < 16; k++) {
						if (((1 << k) & blp) != 0) {
							tgt.retransmit((pid + k + 1) & 0xFFFF);
						}
					}
				}
			} else if (ptype == 206 && (fmt == 1 || fmt == 4)) {
				// PSFB PLI / FIR -> pede keyframe
				plis++;
				if (keyframe != null) {
					keyframe.onKeyframeRequested();
				}
			}
			off += len;
		}
	}

	void close() {
		running = false;
		socket.close();
	}
}
