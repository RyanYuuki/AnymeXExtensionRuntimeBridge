# AnymeX Extension Runtime Bridge

A Flutter plugin providing one unified Dart API to discover, install, manage, and run extension sources and streaming addons across Android, iOS, Windows, macOS, and Linux.

See **[USAGE.md](USAGE.md)** for setup, platform configuration, code examples, and API reference.

---

## Supported Backends

| Backend | Manager ID | Runtime |
|---|---|---|
| **Aniyomi** | `aniyomi` / `aniyomi-desktop` | JVM Bridge |
| **CloudStream** | `cloudstream` / `cloudstream-desktop` | JVM Bridge (`cs3_engine` on Desktop) |
| **Kotatsu** | `kotatsu` / `kotatsu-desktop` | JVM Bridge |
| **Tsundoku** | `tsundoku` / `tsundoku-desktop` | JVM Bridge |
| **Shosetsu** | `shosetsu` | JVM Bridge |
| **iReader** | `ireader` | JVM Bridge |
| **Mangayomi** | `mangayomi` | Dart / QuickJS |
| **Sora** | `sora` | Dart / QuickJS |
| **LnReader** | `lnreader` | Dart / QuickJS |
| **Nuvio** | `nuvio` | Dart / QuickJS |
| **Seanime** | `seanime` | Dart / QuickJS |
| **Yorin** | `yorin` | Dart / QuickJS |
| **Vega** | `vega` | Dart / QuickJS |
| **Legado** | `legado` | Pure Dart |
| **Aidoku** | `aidoku` | WASM (0.8+ Postcard ABI) |
| **Stremio** | `stremio` | HTTP / JSON |
| **TorrServer** | `TorrServerAddon` | Subprocess / iOS Static Framework |

---

## Platform Runtimes

- **Android:** Dynamic DEX host (`anymex_runtime_host.apk`) for JVM backends; native CloudStream plugin dialogs/Compose UI.
- **Desktop (Windows / macOS / Linux):** Sidecar JAR (`anymex_desktop_runtime.jar`) under `Documents/<Project>/Runtime/` using the bundled JRE or system `java`. CloudStream `.cs3` plugins run through an embedded, classloader-isolated `cs3_engine` with headless Compose/Skiko support for plugin settings UI trees.
- **iOS:** Embedded in-process OpenJDK Zero VM (`EmbeddedJvm.mm`) and static `TorrServerKit.xcframework`.

---

## Documentation

- **[Developer Usage Guide (USAGE.md)](USAGE.md)** — Initialization, repos, fetching media, Desktop CloudStream `UiTree`, TorrServer, Android/iOS/Desktop setup, and runtime builds.
- **[Third-Party Notices (NOTICE)](NOTICE)** — Detailed upstream attribution and bundled dependency notices.

---

## Credits & Licenses

Licensed under the Unabandon Public License (UPL), incorporating **GPL-3.0**. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

| Project | Used For | License |
|---|---|---|
| [aayush2622/DartotsuExtensionBridge](https://github.com/aayush2622/DartotsuExtensionBridge) | Base Aniyomi integration, TorrServer addon, iOS OpenJDK Zero VM implementation | UPL / GPL-3.0 |
| [Latrixz/streamlah](https://github.com/Latrixz/streamlah) | Desktop `cs3_engine` & `engine-compose` isolated CloudStream runtime, `UiTree` flattening pattern, Yorin & Vega JS bundles | GPL-3.0 |
| [recloudstream/cloudstream](https://github.com/recloudstream/cloudstream) | CloudStream plugin API & compatibility | GPL-3.0 |
| [aniyomiorg/aniyomi](https://github.com/aniyomiorg/aniyomi) | Aniyomi extension API | Apache-2.0 |
| [KotatsuApp/Kotatsu](https://github.com/KotatsuApp/Kotatsu) | Kotatsu parsers | GPL-3.0 |
| [IReaderOrg/IReader](https://github.com/IReaderOrg/IReader) | iReader novel API | Apache-2.0 |
| [tsundoku-otaku/tsundoku](https://github.com/tsundoku-otaku/tsundoku) | Tsundoku extensions | Apache-2.0 |
| [LNReader/lnreader](https://github.com/LNReader/lnreader) | LnReader extensions | Apache-2.0 |
| [kodjodevf/mangayomi](https://github.com/kodjodevf/mangayomi) | Mangayomi JS extensions | Apache-2.0 |
| [YouROK/TorrServer](https://github.com/YouROK/TorrServer) & [ayman708-UX/torrserver_flutter](https://github.com/ayman708-UX/torrserver_flutter) | TorrServer engine & Dart client | GPL-3.0 |
| [1Selxo/Mangatan](https://github.com/1Selxo/Mangatan) & [kodjodevf/m_extension_server](https://github.com/kodjodevf/m_extension_server) | OpenJDK Zero iOS runtime | GPL-2.0-with-classpath-exception |
