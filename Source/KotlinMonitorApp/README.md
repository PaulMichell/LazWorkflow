# KotlinMonitorApp

The phone client for the Lazarus monitor. The IDE host is `LazAssistantMonitor`. The phone does not call a model provider and does not run tools.

## Protocol

The contract is `Documents/MonitorProtocolV4.md`. Older monitor protocols are not accepted. Rebuild both sides together. A saved TLS pin is 64 hex characters. An empty pin means endpoint-only trust. A nonempty pin that is not 64 hex characters is refused. Connect does not clear a saved pin.

## Connect

The desktop holds one session. It does not keep a list of phones. With pairing codes off, which is the normal path, Connect does not need a code. A second client is refused while that session is held. After the link drops, the next client can connect.

1. Open Assistant > Remote Monitor, choose the LAN endpoint and select Enable.
2. On the phone, open Settings, enter that host address, port, and optional pin, and tap Connect. An empty pin trusts the endpoint.

Turn on Require pairing code only when a code should be required. The code is ten characters, single-use, and expires after two minutes. Three wrong attempts lock pairing until a new code is generated. A saved connection does not need a new code.

## Build and test

Java is the Android Studio JBR. From this directory:

```sh
JAVA_HOME=/home/paul/Projects/AndroidStudio/jbr ./gradlew --offline :protocol:test :app:testDebugUnitTest
```

The protocol module is a JVM library. It must not apply the Android plugin. Unit output for the IDE packages stays under `Lib/`, never under `Source/`.

## What the screen shows

The connection chip is Live, Syncing, Offline, Paired elsewhere, or Busy. Busy comes only from a state-channel status frame. The transcript is a lazy list keyed by turn id and block id. Cached conversations are per host, pinned rows first, then newest. Opening one while the link is down reads Room and does not open a socket. The prompt field stays enabled. Send queues the prompt and shows it as pending until that turn appears. The chip says Offline, and the banner says how many prompts are waiting. A pending prompt can be edited or deleted until it is sent. Stop and New stay off until the link is up.

## Not measured here

No phone was attached when this note was written. Pairing, airplane mode, killing the app, restarting the IDE, History switching, tool approval during a bulk transfer, and offline review of three conversations still need a device. The host harness numbers are in `Documents/MonitorLinkBaseline.md`.
