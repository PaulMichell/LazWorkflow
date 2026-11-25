# KotlinMonitorApp

The phone client for the Lazarus monitor. The IDE host is `LazAssistantMonitor`. The phone does not call a model provider and does not run tools.

## Protocol

Version 4 is `Documents/MonitorProtocolV4.md`. The golden messages are `Tests/Fixtures/Monitor/v4/`. The host is one HTTPS listener on port 56122. The phone sends a pulse and fetches what changed. Catalogue 3 is gone from this tree; it remains at the `monitor-catalogue3-final` tag. Rebuild both sides together. A saved TLS pin is 64 hex characters. An empty pin means endpoint-only trust. A nonempty pin that is not 64 hex characters is refused. Connect does not clear a saved pin.

## Pair a phone

After rebuilding and restarting Lazarus and installing the updated phone app:

1. Open Assistant > Remote Monitor. Enable the listener. The address is the LAN address, not a virtual adapter. The port defaults to 56122.
2. Select Generate pairing code. The read-only field shows the ten-character code. It is single-use and expires after two minutes.
3. On the phone, open Settings, enter that host address and port, enter the code in Pairing code, and tap Connect.

Generate another code if it expires or is rejected. A saved token does not need a new code. Catalogue 3 pairings do not carry over. Only loopback connections may pair without an armed code.

## Build and test

Java is the Android Studio JBR. From this directory:

```sh
JAVA_HOME=/home/paul/Projects/AndroidStudio/jbr ./gradlew --offline :protocol:test :app:testDebugUnitTest
```

The protocol module is a JVM library. It must not apply the Android plugin. Unit output for the IDE packages stays under `Lib/`, never under `Source/`.

## What the screen shows

The connection chip is Live, Busy, Reconnecting, Offline, Unpaired or Pin changed. Busy comes from the pulse, not from a timer. The transcript is a lazy list keyed by turn id and block id. Cached conversations are per host, pinned rows first, then newest. Opening one while the link is down reads Room and does not open a socket. The prompt field stays enabled. Send queues the prompt and shows it as pending until that turn appears. The chip says Offline, and the banner says how many prompts are waiting. A pending prompt can be edited or deleted until it is sent. Stop and New stay off until the link is up.

## Not measured here

No phone was attached when this note was written. Pairing, airplane mode, killing the app, restarting the IDE, History switching, tool approval during a bulk transfer, and offline review of three conversations still need a device. The host harness numbers are in `Documents/MonitorLinkBaseline.md`.
