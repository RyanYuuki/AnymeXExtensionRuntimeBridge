# Developer Usage Guide

Integration guide for `anymex_extension_runtime_bridge`.

---

## 1. Initialization

Call once at app startup before accessing `ExtensionManager`:

```dart
await AnymeXExtensionBridge.init(
  projectName: 'AnymeX',
  getDirectory: myDirectoryResolver,
);

await AnymeXRuntimeBridge.checkAndInitialize();

if (!AnymeXRuntimeBridge.controller.isReady.value) {
  await AnymeXRuntimeBridge.setupRuntime();
}

final extManager = Get.find<ExtensionManager>();
await extManager.onRuntimeBridgeInitialization();
```

---

## 2. Repositories & Extensions

```dart
final extManager = Get.find<ExtensionManager>();

await extManager.addRepo(repoUrl, ItemType.anime, 'cloudstream');
await extManager.refreshExtensions(refreshAvailableSource: true);

final source = extManager.installedAnimeExtensions.first;

await extManager.updateAll();
await extManager.removeRepo(repo, ItemType.anime);
```

### Manager IDs

- **JVM Bridge (Android / iOS):** `aniyomi`, `cloudstream`, `kotatsu`, `tsundoku`, `shosetsu`, `ireader`
- **JVM Bridge (Desktop):** `aniyomi-desktop`, `cloudstream-desktop`, `kotatsu-desktop`, `tsundoku-desktop`, `shosetsu`, `ireader`
- **Non-JVM (all platforms):** `mangayomi`, `sora`, `lnreader`, `nuvio`, `seanime`, `yorin`, `vega`, `legado`, `aidoku`, `stremio`

---

## 3. Using Sources (`SourceMethods`)

Every installed source exposes the same `methods` interface:

```dart
final popular = await source.methods.getPopular(1);
final latest = await source.methods.getLatestUpdates(1);
final results = await source.methods.search('one piece', 1, []);
final details = await source.methods.getDetail(results.list.first);

final videos = await source.methods.getVideoList(details.episodes.first);

final pages = await source.methods.getPageList(details.episodes.first);

final text = await source.methods.getNovelContent(
  details.episodes.first.name,
  details.episodes.first.url,
);
```

For streaming video results incrementally, subscribe to `source.methods.getVideoListStream(episode)`.

For extension settings:
- **Aniyomi & preference-based sources:** `getPreference()` / `setPreference(pref, value)`.
- **Android CloudStream:** `CloudStreamSourceMethods(source).openNativeSettings()`.
- **Desktop CloudStream:** Use `Cs3IsolatedClient` (`openSettings`, `uiAction`, `closeUi`, `addEventListener`, `removeEventListener`) to render live `UiTree` JSON events (supports both classic Android Views and Compose plugins via `engine-compose` + Skiko).

---

## 4. Desktop CloudStream (`Cs3IsolatedClient`)

On Desktop, `.cs3` plugins are downloaded directly without calling `convertCs3`. `cs3_engine` converts and caches `classes.dex` internally under `~/.anymex/cs3_data/converted/`.

```dart
final cs3Path = await Cs3IsolatedClient.resolveCs3Path(source);
if (cs3Path != null) {
  Cs3IsolatedClient.addEventListener((event) {
  });
  await Cs3IsolatedClient.loadPlugin(cs3Path);
  final res = await Cs3IsolatedClient.openSettings(cs3Path);
}
```

Events emitted on the listener include:
- `ui` — `{session, plugin, windows: [...]}`
- `uiClosed` — `{session, plugin, reason, actions, error?}`
- `toast` — `{text}` / `{message}`

Always close sessions with `Cs3IsolatedClient.closeUi(session: id, force: true)` on dismiss and remove your listener with `Cs3IsolatedClient.removeEventListener(...)`. Only call `reloadPlugin(cs3Path)` when settings were actually mutated (or `reason == 'restart'`).

---

## 5. TorrServer Addon

```dart
final addon = TorrServerAddon();
await addon.initialize();

if (!addon.installed.value) {
  await addon.install();
}

await addon.start();

final stream = await addon.startStream(
  TorrentStreamRequest(
    torrentUrl: 'magnet:?xt=urn:btih:...',
    fileIndex: 0,
  ),
);

print('Stream URL: ${stream.streamUrl}');
await addon.stopStream(stream.hash);
```

---

## 6. Host App Setup

### Android

In `android/app/src/main/AndroidManifest.xml`:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">

    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" />
    <uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" />
    <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" />
    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />
    <uses-permission android:name="android.permission.REQUEST_DELETE_PACKAGES" />
    <uses-permission android:name="android.permission.READ_MEDIA_AUDIO" />
    <uses-permission android:name="android.permission.READ_MEDIA_VIDEO" />
    <uses-permission
        android:name="android.permission.QUERY_ALL_PACKAGES"
        tools:ignore="QueryAllPackagesPermission" />
    <uses-permission android:name="android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION" />
</manifest>
```

In `android/app/build.gradle`:

```gradle
android {
    packagingOptions {
        resources {
            exclude 'META-INF/versions/9/OSGI-INF/MANIFEST.MF'
        }
    }
}
```

Then run:

```bash
flutter clean && flutter pub get && flutter build apk
```

### Desktop (Windows / macOS / Linux)

The runtime host lives in `Documents/<ProjectName>/Runtime/` on all desktop platforms:
- `anymex_desktop_runtime.jar`
- `jre/` (optional — falls back to system `java` if available in `PATH`)
- `metadata.json`

### iOS (Sideloading)

Download and stage the embedded JVM and TorrServer static frameworks:

```bash
cd ios
bash PrepareEmbeddedRuntime.sh
bash PrepareTorrServerRuntime.sh
```

---

## 7. Building Runtime Hosts

`RuntimeBridges/` is a unified Gradle multi-module project (`:shared`, `:android`, `:desktop`, `:kotatsu_ext`). Use JDK 17 (e.g., Android Studio JBR):

```bash
cd RuntimeBridges
./gradlew :android:assembleRelease :desktop:shadowJar --no-daemon
```

- Android APK: `RuntimeBridges/Android/app/build/outputs/apk/release/`
- Desktop JAR: `RuntimeBridges/Desktop/build/libs/desktop_bridge.jar` (deploy as `anymex_desktop_runtime.jar` inside `Documents/<ProjectName>/Runtime/`).

---

## 8. API Quick Reference

### `AnymeXExtensionBridge`

| Member | Description |
|---|---|
| `init(...)` | Initialize project name, directories, and KV/repo stores |
| `dispose()` | Clean up resources and stop active bridges |
| `isSupportedPlatform` | Whether the current platform is supported |

### `ExtensionManager`

| Member | Description |
|---|---|
| `installed{Anime,Manga,Novel}Extensions` | Reactive lists of installed sources |
| `available{Anime,Manga,Novel}Extensions` | Reactive lists of available repo sources |
| `addRepo(url, type, managerId)` | Add a repository to a manager |
| `removeRepo(repo, type)` | Remove a repository |
| `refreshExtensions(...)` | Refresh installed and/or available sources |
| `updateAll()` | Update all sources with pending updates |
| `onRuntimeBridgeInitialization()` | Register JVM-backed managers after host boot |

### `SourceMethods`

| Method | Description |
|---|---|
| `getPopular(page)` | Fetch popular items |
| `getLatestUpdates(page)` | Fetch latest updates |
| `search(query, page, filters)` | Search content |
| `getDetail(media)` | Fetch full media details |
| `getVideoList(episode)` | Fetch video streams |
| `getVideoListStream(episode)` | Stream video results incrementally |
| `getPageList(episode)` | Fetch manga page URLs |
| `getNovelContent(title, id)` | Fetch novel chapter content |
| `getPreference()` / `setPreference(pref, value)` | Read/write extension preferences |
