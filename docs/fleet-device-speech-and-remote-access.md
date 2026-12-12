# Fleet devices: speech-to-text and access away from home

Two additions for third-party paired devices (see
[fleet-device-pairing.md](fleet-device-pairing.md) for framing, enrollment,
signing, and the encrypted channel):

1. `mobile.speech.transcribe`: the device records audio, the Mac turns it into
   text on-device.
2. A recipe for reaching the Mac when the device is not on the Mac's network
   (for example on a phone hotspot), using Tailscale Funnel.

## 1. `mobile.speech.transcribe`

Advertised as capability `speech.transcribe.v1` in `mobile.host.status`. Like
every method other than `mobile.host.status` and `mobile.pairing.enroll`, the
request must be signed by a paired device.

### Request

```json
{"id": "9", "method": "mobile.speech.transcribe", "params": {
  "audio_b64": "<base64 of a WAV file>",
  "locale": "zh-CN",
  "hints": ["cargo", "pull request"]
}, "auth": {...}}
```

| Param | Required | Meaning |
|-------|----------|---------|
| `audio_b64` | yes | Base64 of a RIFF/WAVE file: 16-bit integer PCM, mono, **16 kHz recommended**. Stereo is downmixed; any rate from 8 to 48 kHz is resampled. Standard or URL-safe base64, padding optional. |
| `locale` | no | BCP-47 identifier. Default `zh-CN`. `_` is accepted for `-`. |
| `hints` | no | Up to 64 phrases (64 characters each) to bias recognition toward names and code terms. |

A streaming recorder that cannot patch the WAV header may write 0 or
`0xFFFFFFFF` as the `data` chunk size; the rest of the buffer is used.

### Result

```json
{"id": "9", "ok": true, "result": {
  "text": "帮我看一下这个 pull request，然后跑一下单元测试。",
  "locale": "zh-CN",
  "duration_ms": 4992,
  "engine": "speech_analyzer",
  "processing_ms": 508
}}
```

| Field | Meaning |
|-------|---------|
| `text` | The transcript, trimmed. Empty when nothing was said. |
| `locale` | The locale the recognizer actually used. |
| `duration_ms` | Length of the submitted audio. |
| `engine` | `speech_analyzer` (macOS 26+) or `sf_speech_recognizer` (older macOS). |
| `processing_ms` | Time the Mac spent, including decoding. |

### Limits

- At most **60 s** of audio (0.5 s tolerance), at least 100 ms.
- `audio_b64` at most 8,000,000 characters. 60 s of 16 kHz mono is about
  1.9 MB of PCM, 2.6 MB as base64, well inside the 8 MiB frame limit.
- One transcription at a time per Mac; a concurrent request gets `busy`.
- A recognition pass is cut off after 60 s (`transcription_timeout`). Typical
  times on Apple silicon: 0.5 s for 5 s of audio, 4 s for 60 s. Give the
  request a client timeout of at least 90 s.

### Errors

Errors carry `error.code` and, where useful, `error.data` (string values plus
a boolean `retryable`).

| Code | Meaning | Retry? |
|------|---------|--------|
| `invalid_params` | `audio_b64` missing or not base64, malformed `locale` or `hints`. | no |
| `audio_too_large` | `audio_b64` exceeds the length cap. | no |
| `invalid_audio` | Not a RIFF/WAVE file, or not 16-bit PCM, 1–2 channels, 8–48 kHz. | no |
| `audio_too_long` | Longer than 60 s. `data.max_duration_ms`, `data.duration_ms`. | no |
| `audio_too_short` | Shorter than 100 ms. | no |
| `unsupported_locale` | No on-device model for the locale. `data.supported_locales` is a comma-separated list. | no |
| `speech_model_downloading` | The Mac is downloading the on-device model for this locale (first use only). | yes, after a few seconds |
| `speech_unavailable` | The recognizer is temporarily unavailable. | yes |
| `speech_permission_required` / `speech_permission_denied` | Older macOS only: the user has not allowed Speech Recognition for Fleet. | after the user acts on the Mac |
| `busy` | Another transcription is running. | yes |
| `transcription_timeout` | Recognition took longer than 60 s. | yes |
| `transcription_failed` | Any other recognizer failure; `message` has details. | maybe |

### Engines and permissions

Recognition never leaves the Mac.

- **macOS 26 and later** use `SpeechAnalyzer` with `SpeechTranscriber`. This
  needs no Speech Recognition permission and shows no prompt. The first request
  for a locale may trigger a one-time model download from Apple
  (`speech_model_downloading` until it finishes). Mandarin with embedded
  English and code terms works; pass `hints` for project-specific words.
- **macOS 14 and 15** fall back to `SFSpeechRecognizer` with
  `requiresOnDeviceRecognition`. The first request shows the Speech
  Recognition prompt on the Mac (the request waits up to 30 s for an answer).
  A locale without an on-device model returns `unsupported_locale`; the
  fallback never uses Apple's servers.

## 2. Reaching the Mac away from home

The device needs a TCP path to the Mac's mobile host port (default `58465`).
On the home LAN or over Tailscale that is direct. On a phone hotspot it is
not: an ESP32 cannot run Tailscale or iroh, and hotspot clients do not use the
phone's VPN.

### Recommended: Tailscale Funnel, TLS-terminated TCP

Funnel gives the Mac a public name, `<machine>.<tailnet>.ts.net`, with a
publicly trusted certificate. With `--tls-terminated-tcp`, Tailscale on the
Mac terminates TLS and forwards the plaintext byte stream to a TCP target. The
device opens TLS to that name, then speaks Fleet's protocol inside it, ideally
the encrypted channel (section 4 of the pairing doc), so the Mac is
authenticated by the pairing secret and not only by the certificate.

```
device ──TLS──▶ Funnel ingress ──(Tailscale)──▶ tailscaled on the Mac
        (443)                                  └─TCP─▶ Fleet :58465
                                                        FLN1 channel + signed frames
```

**Constraints**

- Funnel listens only on ports **443, 8443, and 10000**.
- The tailnet must have MagicDNS and HTTPS certificates enabled, and the
  policy file must grant the node the `funnel` attribute. If either is
  missing, `tailscale funnel` prints a link that enables it.
- The forward target cannot be `127.0.0.1`: release builds of Fleet refuse
  loopback connections. Forward to the Mac's **LAN address** instead; Fleet
  listens on all interfaces, and a connection from the Mac to its own LAN
  address arrives with a non-loopback peer. Forwarding to the Mac's own
  Tailscale IP (`100.x`) does not work: macOS routes that address into the
  Tailscale tunnel, which does not hairpin it back.
- The LAN address changes when the Mac changes networks or the DHCP lease
  changes. Reserve it in the router, and re-run the setup command when the
  Mac moves.
- The Mac must stay awake (`caffeinate -dimsu` or Fleet's caffeine control).

**Setup** (run on the Mac):

```bash
# 0. Find the listener port and the LAN address.
lsof -nP -iTCP -sTCP:LISTEN | grep -i fleet      # expect *:58465
LAN_IP=$(ipconfig getifaddr en0)                  # Wi-Fi; use en1/en5... for Ethernet
echo "$LAN_IP"

# 1. Admin console (once): DNS page → enable MagicDNS and HTTPS Certificates.
#    Access controls → add to the policy file:
#      "nodeAttrs": [
#        {"target": ["autogroup:member"], "attr": ["funnel"]}
#      ]
#    (or target only your own login, e.g. "you@example.com").

# 2. Publish Fleet's port as TLS-terminated TCP on 443.
tailscale funnel --bg --tls-terminated-tcp=443 "tcp://$LAN_IP:58465"

# 3. Check.
tailscale funnel status
```

**Verify from outside** (phone hotspot or any machine off the tailnet):

```bash
python3 - mac-name.your-tailnet.ts.net <<'EOF'
import json, socket, ssl, struct, sys
host = sys.argv[1]
s = ssl.create_default_context().wrap_socket(
    socket.create_connection((host, 443), timeout=10), server_hostname=host)
body = json.dumps({"id": "1", "method": "mobile.host.status", "params": {}}).encode()
s.sendall(struct.pack(">I", len(body)) + body)
n = struct.unpack(">I", s.recv(4))[0]
data = b""
while len(data) < n:
    data += s.recv(n - len(data))
print("speech" , "speech.transcribe.v1" in json.loads(data)["result"]["capabilities"])
EOF
```

**Turn it off**:

```bash
tailscale funnel --tls-terminated-tcp=443 off   # or: tailscale funnel reset
```

**Device configuration.** Pair at home as usual. Then add a second route
`<machine>.<tailnet>.ts.net:443` flagged *TLS*: open TLS with SNI set to that
name and verify against the public web PKI (Funnel uses Let's Encrypt; the ESP-IDF
certificate bundle includes ISRG Root X1), then send `FLN1` and continue
exactly as on the LAN. Try the LAN route first and fall back to the Funnel
route.

### What the public internet can reach

With Funnel on, anyone who knows the name can open a TLS connection to the
listener. Tailscale certificates are recorded in Certificate Transparency
logs, so assume the name is known and expect scanners.

Without a pairing secret, a client can:

- call `mobile.host.status`. The unauthenticated reply contains the
  capability list, `terminal_fidelity`, the terminal theme colors, and an empty
  `routes` array: no Mac name, device id, account, workspace, or terminal
  content. It does reveal that the host runs Fleet/cmux and roughly which
  version (from the capability set).
- call `mobile.pairing.enroll`. It needs an HMAC proof made with the 32-byte
  offer key from a QR code that is on screen, single-use, and expires after
  10 minutes.
- start the encrypted channel. An unknown pairing or offer id gets
  `unknown_key` and the connection closes; ids are random UUIDs or 32-byte
  values, so they cannot be guessed.

Everything else, `mobile.speech.transcribe` included, needs a request signed
with the pairing secret, a timestamp within 5 minutes, and an unused nonce.
Revoke a lost device from the Mac's Paired Devices list.

Residual risks:

- **Pre-authentication code is internet-facing.** Frame parsing, JSON
  decoding, and the X25519 handshake now accept input from anyone, not just
  the LAN or tailnet.
- **Connection exhaustion.** The listener serves at most 10 connections. A
  client holding 10 idle connections can lock the device out (it cannot do
  anything else). Turn Funnel off if that happens.
- **Tailscale sees metadata, not content.** TLS terminates on the Mac, and the
  Fleet channel inside it is end-to-end encrypted.

Keeping Funnel on only while away from home narrows the exposure.

### Alternatives considered

| Option | Verdict |
|--------|---------|
| Tailscale or iroh on the device | No: neither runs on an ESP32 (no Tailscale client; iroh needs QUIC plus far more memory). |
| Phone's VPN | No: hotspot clients bypass the phone's VPN on iOS, and on Android without root. |
| Cloudflare Tunnel | No for raw TCP: public hostnames carry only HTTP/WebSocket, and arbitrary TCP needs `cloudflared` on the client. It would need a WebSocket-to-TCP bridge on the Mac plus a domain. |
| Small VPS relay | Works and keeps the Mac off the public internet: a VPS on the tailnet runs a TLS-terminating TCP proxy (stunnel, HAProxy, Caddy layer4) to the Mac's `100.x` address on `58465`. The Mac sees a tailnet peer, so no loopback issue. Costs a server to run and patch. |
| Router port forward plus dynamic DNS | Works without third parties (the FLN1 channel already encrypts and authenticates the Mac), but exposes the home IP and only works while the Mac is at home. |

Funnel is recommended because it needs nothing new on the Mac or the device
beyond a TLS client, and it turns on and off with one command.
