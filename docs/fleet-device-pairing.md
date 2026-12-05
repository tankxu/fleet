# Fleet device pairing protocol

How a device (Fleet for iPhone, or a third-party client such as an ESP32 or an
embedded Linux board) pairs with a Fleet Mac and authenticates its requests.
No account and no server are involved: trust is established by scanning (or
pasting) a one-time code shown on the Mac, and every later request is signed
with a secret derived during that enrollment.

The reference implementation is `CmxDevicePairingCrypto` in
`Packages/Shared/CMUXMobileCore`. The known-answer vectors at the end are
asserted by `CmxDevicePairingVectorTests` and were cross-checked against an
independent Python implementation.

## Transport

- Plain TCP to the Mac's mobile host port (default `58465`). The Mac listens
  on all interfaces, so the client may connect over Tailscale, WireGuard, or
  the local network.
- Every message is one frame: a 4-byte big-endian length, then that many bytes
  of UTF-8 JSON. Frames are at most 8 MiB.
- Request: `{"id": "<string>", "method": "<name>", "params": {...}, "auth": {...}}`.
- Response: `{"id": "<same>", "ok": true, "result": {...}}` or
  `{"id": "<same>", "ok": false, "error": {"code": "<code>", "message": "<text>"}}`.

**Confidentiality.** Plain frames authenticate requests but are not
encrypted. Over Tailscale or WireGuard the tunnel encrypts. On a plain LAN,
use the encrypted local channel (section 4), which the Fleet iPhone app always
does for local-network addresses: without it, terminal text is visible to
anyone on that network (the pairing secret is still never sent, and requests
still cannot be replayed, altered, or forged).

## Encoding

- Binary values (keys, proofs, signatures, nonces) are **unpadded base64url**
  (RFC 4648 §5).
- Signed messages join their fields with a single `\n` (0x0A). No field can
  contain `\n`: ids and nonces are restricted to `A–Z a–z 0–9 - _`, and RPC
  method names are ASCII without whitespace.
- HMAC is HMAC-SHA256. HKDF is HKDF-SHA256 (RFC 5869). Key agreement is X25519
  (RFC 7748) with raw 32-byte keys.

## 1. The pairing code

The Mac's pairing window shows a QR code, and **Copy Pairing Link** copies the
same text:

```
fleet-ios://attach?v=4&c=<code_id>&k=<offer_key>&pc=<n>&av=<version>&ab=<build>&r=<host>:<port>[&r=<host>:<port>...]
```

| Item | Meaning |
|------|---------|
| `c`  | Code id: public handle, 1–64 base64url characters |
| `k`  | Offer key: 32 random bytes, base64url. **This is the secret.** |
| `r`  | A Mac address to dial, `host:port` (IPv6 in brackets). Repeated. |
| `pc`, `av`, `ab` | Compatibility level and Mac app version/build; informational |

Each code enrolls **one** device and expires **10 minutes** after it is shown.
The Mac re-mints the displayed code shortly before it expires; after a device
pairs, **Pair Another Device** shows a fresh one.

## 2. Enrollment

1. Generate an X25519 key pair `(client_sk, client_pk)`.
2. Compute
   `request_proof = HMAC(offer_key, "fleet-enroll-v1/request\n" + code_id + "\n" + b64url(client_pk))`.
3. Send, with **no** `auth` member:

   ```json
   {"id": "1", "method": "mobile.pairing.enroll", "params": {
     "code_id": "<code_id>",
     "client_public_key": "<b64url(client_pk)>",
     "client_name": "Desk display",
     "proof": "<b64url(request_proof)>"
   }}
   ```

   `client_name` is shown in the Mac's Paired Devices list (max 80 characters).

4. On success the result is:

   ```json
   {"pairing_id": "<uuid>", "mac_public_key": "<b64url>", "mac_device_id": "<id>", "proof": "<b64url>"}
   ```

   A used, expired, or unknown code fails with `pairing_code_invalid`.

5. **Verify the Mac before trusting it**:
   `HMAC(offer_key, "fleet-enroll-v1/response\n" + code_id + "\n" + pairing_id + "\n" + mac_public_key + "\n" + client_public_key)`
   must equal `proof` (compare in constant time; the two keys are the
   base64url strings exactly as sent). A mismatch means you are not talking to
   the Mac that showed the code: abort.

6. Derive the pairing secret:

   ```
   shared         = X25519(client_sk, mac_pk)
   pairing_secret = HKDF(ikm = shared, salt = offer_key,
                         info = "fleet-pairing-v1\n" + pairing_id, length = 32)
   ```

7. Store `pairing_id`, `pairing_secret`, and `mac_device_id` in the device's
   secure storage. Discard `client_sk` and `offer_key`.

## 3. Signing requests

Every request except `mobile.host.status` and `mobile.pairing.enroll` must be
signed. The signature covers the **entire request frame** (method, params,
and every auth member), so a captured request can be neither replayed nor
altered.

1. Pick a fresh `nonce` (16 random bytes, base64url) and the current time
   `ts` (milliseconds since the Unix epoch, a JSON integer).
2. Serialize the request with this `auth` member, where the `sig` value is the
   literal placeholder `fleet-sig:` followed by the nonce:

   ```json
   {"id":"7","method":"workspace.list","params":{},"auth":{"pairing_id":"<id>","ts":1760000000000,"nonce":"<nonce>","sig":"fleet-sig:<nonce>"}}
   ```

   Any key order and whitespace are fine: the Mac verifies the bytes you send.
3. `sig = HMAC(pairing_secret, "fleet-rpc-v2\n" + <those exact bytes>)`.
4. Replace the placeholder string `"fleet-sig:<nonce>"` (it occurs exactly
   once) with `"<b64url(sig)>"` and send the result as the frame payload.

The Mac reverses step 4 (replacing the one occurrence of the received `sig`
value with the placeholder), recomputes the HMAC, and compares in constant
time. It also requires:

- `ts` within **5 minutes** of its own clock, so the device needs roughly
  correct time (SNTP is enough);
- a `nonce` it has not seen for that pairing within the last 10 minutes.

Other auth members (such as `attach_token`) may be present; they are covered by
the signature like everything else.

Errors: `unauthorized` (bad signature, stale timestamp, replayed nonce, or
missing auth) and `pairing_revoked` (the Mac unpaired this device; enroll
again with a new code).

`mobile.host.status` works without auth. Signed, its result also includes the
Mac's identity (`mac_device_id`, `mac_display_name`) and `sealed_routes`:
where the Mac can be reached over the encrypted local channel (section 4)
right now.

```json
"sealed_routes": [{"host": "100.101.102.103", "port": 58465},
                  {"host": "192.168.1.103", "port": 58465}]
```

Tailscale addresses come first (they work at home and away), then private LAN
and WireGuard addresses, then the Mac's Bonjour name (`<name>.local`, which
keeps resolving after a DHCP change). The pairing QR's `l=` items follow the
same order. The order is a preference, not a reachability promise: a
Tailscale address on a device whose Tailscale is off, or a home LAN address
away from home, usually drops packets until the connect timeout instead of
failing fast. Fleet for iPhone therefore probes every address with a short
TCP connect before dialing and dials the ones that answer first; a device
that dials strictly in order should at least keep its connect timeout short.
The list changes when the Mac changes networks or its
DHCP lease changes, so after each signed status a device should put these
ahead of its saved addresses instead of dialing the QR's addresses forever
(keeping a recent previous address or two as a fallback helps a device that
only has the LAN once the Mac returns to it). Every
entry is dialed sealed, so a wrong address can fail but cannot impersonate the
Mac. The field is absent on Macs that predate it.

**Not covered by plain frames:** responses from the Mac are not signed. On an
untrusted network an active attacker could alter what the device displays (but
not what it executes on the Mac). Use the encrypted local channel, Tailscale,
or WireGuard when that matters.

## 4. Encrypted local channel

A client may seal the whole connection. The Mac tells the two apart by the
first four bytes: a sealed connection starts with ASCII `FLN1` (read as a frame
length that is ~1.18 GB, which no plain frame can be). After the magic, every
message is a *record*: a 4-byte big-endian length, then the body. Handshake
records are at most 4096 bytes.

**Channel key `K`** (32 bytes, HKDF-SHA256 with no salt):

- Paired device: `HKDF(ikm = pairing secret, info = "fleet-lan-v1/pairing")`.
- Enrolling from a QR: `HKDF(ikm = offer key k, info = "fleet-lan-v1/offer")`.
  Looking the offer up does not consume it; enrollment over the channel does.

**Handshake.**

1. Client sends `FLN1`, then a record holding JSON
   `{"v":1,"m":"p"|"o","id":<pairing id | code id>,"e":<b64url X25519 public key>}`
   (`m` is `p` for a pairing, `o` for an offer; the Mac uses these exact bytes).
2. Mac replies with a record holding `{"e":<b64url X25519 public key>,"p":<b64url proof>}`,
   or `{"error":"unknown_key"}` and closes when it has no such pairing or live
   offer. Let `T = SHA-256("fleet-lan-v1/transcript\n" ‖ hello bytes ‖ "\n" ‖ Mac public key)`.
   The proof is `HMAC-SHA256(K, "fleet-lan-v1/mac-proof\n" ‖ T)`; the client
   must verify it before sending anything else. It proves the peer is the
   paired Mac.
3. Both sides compute the X25519 agreement `Z` of the two ephemeral keys and
   derive, with HKDF-SHA256 over `Z` salted with `K`:
   `client→Mac = HKDF(Z, salt K, info "fleet-lan-v1/c2s\n" ‖ T)` and
   `Mac→client = HKDF(Z, salt K, info "fleet-lan-v1/s2c\n" ‖ T)`.

**Records.** Each later record body is ChaCha20-Poly1305 ciphertext ‖ 16-byte
tag, with no associated data. The 12-byte nonce is 4 zero bytes then a 64-bit
big-endian counter that starts at 0 for each direction and increments per
record. Plaintext per record is at most 64 KiB. The plaintext stream carries
ordinary frames exactly as above, signatures included. A record that fails to
open ends the connection.

The ephemeral keys give forward secrecy; salting with `K` means a peer without
the pairing secret (or the QR) can neither read nor forge records.

## Known-answer vectors

Inputs:

| Input | Value |
|-------|-------|
| `offer_key` | bytes `00 01 02 … 1f` |
| `code_id` | `c0de` |
| `client_sk` | 32 bytes of `0x11` |
| Mac private key | 32 bytes of `0x22` |
| `pairing_id` | `11111111-2222-4333-8444-555555555555` |
| unsigned frame | `{"id":"1","method":"workspace.list","params":{},"auth":{"pairing_id":"11111111-2222-4333-8444-555555555555","ts":1760000000000,"nonce":"AAAAAAAAAAAAAAAAAAAAAA","sig":"fleet-sig:AAAAAAAAAAAAAAAAAAAAAA"}}` |

Outputs (base64url):

| Output | Value |
|--------|-------|
| `client_public_key` | `e06Qm75__kTEZaIgA31gjuNYl9Me-XLwf3SJLLD3PxM` |
| `mac_public_key` | `D6poTtKIZ7l_Smot7l34zpdOdrcBjj8iocTPJnhXDyA` |
| request `proof` | `jOILp6wUh2fmO4s0pB42YtU02AVoYV1Z6B0FQWJ0BN4` |
| response `proof` | `HAslAaWvbTIQ62WCijHnQTJbj7Xl7SOrUILyanEsW_w` |
| `pairing_secret` | `QqPCIlXUDLU466V7Bf1uJZtvLZeZV1YMyj4FR4MEvF8` |
| `sig` | `o28xiZamdxr7lZ2B2FIVUqSH0AQpnwJOY5k9s5UhzfI` |
