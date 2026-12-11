# Devices: Xcode on your iPhone from anywhere

Xcode's wireless debugging only finds a device on the Mac's own network. With
Fleet running and Tailscale on both ends, you can leave the Mac at home, take the
iPhone or iPad with you, and keep building, running and debugging on it from
Xcode, `xcodebuild`, `devicectl` or `fleet device run`, as if it were on the desk.

Fleet does what [RoamRun](https://github.com/mh-mobile/RoamRun) does, with its
bridge built in (RoamRun's code, MIT licensed): it announces the device on this
Mac's network with this Mac as its address, so `remotepairingd` connects to Fleet,
and Fleet relays those bytes to the device over Tailscale without reading them.
Pairing and encryption stay end to end between the Mac and the device.

## What you need

- A Mac with an administrator account (the bridge reads `remotepairingd`'s log).
- The device on iOS 17.4 or later, paired with this Mac's Xcode once (USB,
  Developer Mode on).
- Tailscale on the Mac and the device, signed in to the same tailnet.
- Away from home: the device on some Wi‑Fi with internet (a café, a hotel, another
  phone's hotspot) and unlocked when a session starts. Cellular alone can't start one.

## Adding a device (once)

With the device unlocked on this Mac's Wi‑Fi:

- **View → Devices…** → **Add Device…**: pick the device, check its Tailscale peer
  (Fleet matches it by address when it can), name it, **Add and Start**.
- Or from a terminal:

  ```
  fleet device scan
  fleet device add Tanks-Air --tailscale iphone184 --name iPhone
  ```

## Using it

A device whose bridge is on shows one of:

| State | Meaning |
|---|---|
| **On this Wi‑Fi** | The device is here; Xcode reaches it directly and the bridge stands aside. It takes over by itself when the device leaves. |
| **Ready for Xcode** | Xcode reaches the device through the bridge, over Tailscale. |
| **Waiting for device** | The bridge is up; the device is asleep, locked or not on a Wi‑Fi. |
| **Needs attention** | The window, `fleet device list` and a notification say what to do. |

Both **On this Wi‑Fi** and **Ready for Xcode** mean you can pick the device in
Xcode and press Run. Bridges you leave on come back when Fleet restarts, are
retried after errors and restart when this Mac's address changes.

```
fleet device list                       # devices and their bridges
fleet device status iPhone --wait 60     # exits 0 once Xcode can reach it
fleet device up iPhone / down iPhone
fleet device run iPhone                  # in a project folder: build, install, launch
fleet device run iPhone --logs           # … and stream its output
fleet device install iPhone build/App.ipa
fleet device logs iPhone com.example.App # relaunch and stream print/os_log
fleet device screenshot iPhone shot.png
fleet device udid iPhone                 # for xcodebuild -destination id=… / devicectl --device
fleet device doctor                      # what is wrong, and how to fix it
```

`<device>` is the saved name (any case, or a unique prefix) or a UDID prefix; with
one saved device you can leave it out.

Chief knows these commands too ("my iPhone ready?", "run SomaLoop on my phone"):
it reads and switches bridges without asking, and asks before it builds or
installs anything.

## When something goes wrong

Run `fleet device doctor` (or **Check Setup** in the window) first.

| What you see | What to do |
|---|---|
| Waiting for device | Unlock the device and keep its screen on, on a Wi‑Fi. |
| Tailscale on the device looks connected but nothing passes | Turn its VPN off and on. |
| Stops working after the device restarted | Its pairing port changed: the device's menu → **Find RemotePairing Port**, or `fleet device find-port iPhone`. |
| "doesn't recognize the pairing" | Re-pair in Xcode over USB, then remove the device here and add it again. |

While debugging away, keep the device unlocked (Tailscale on it pauses when it
sleeps) and the Mac awake. Debugging over the bridge is slower than on the same
Wi‑Fi.

Left out for now: RoamRun's on-device screen control, over-the-air installs and
pairing a Mac that was never near the device.

## Files

`~/Library/Application Support/<Fleet's bundle id>/DeviceBridge/`: the saved
devices (`profiles.json`) and the bridges' status. The stand-in records are
`dns-sd -P` processes named `fb-….fleetbridge.local`; Fleet stops any a crash
left behind when it next starts.
