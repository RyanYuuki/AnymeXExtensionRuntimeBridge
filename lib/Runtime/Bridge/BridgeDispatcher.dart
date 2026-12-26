import 'dart:async';
import 'dart:io';
import 'package:get/get.dart';
import 'SidecarBridge.dart';
import '../RuntimeController.dart';
import '../RuntimePaths.dart';
import '../../Engines/JavaEngine/Bridge/EmbeddedJvmBridge.dart';

enum BridgeType { jni, sidecar }

class BridgeDispatcher {
  static final BridgeDispatcher _instance = BridgeDispatcher._internal();
  factory BridgeDispatcher() => _instance;
  BridgeDispatcher._internal();

  BridgeType get mode => BridgeType.sidecar;

  bool get isInitialized =>
      Platform.isIOS ? EmbeddedJvmBridge().isLoaded : SidecarBridge().isInitialized;

  void setMode(BridgeType mode) {}

  Future<void> initialize(String bridgeJarPath) async {
    if (Platform.isIOS) {
      await EmbeddedJvmBridge().init(pluginJarPath: bridgeJarPath);
      return;
    }
    await SidecarBridge().initialize(bridgeJarPath);
  }

  Future<void> ensureInitialized() async {
    if (isInitialized) return;
    if (!Get.isRegistered<RuntimeController>() ||
        !RuntimeController.it.isReady.value) {
      return;
    }
    final bridgeJarPath = await RuntimePaths().bridgePath;
    await initialize(bridgeJarPath);
  }

  Future<dynamic> invokeMethod(
    String method,
    Map<String, dynamic> args, {
    Duration timeout = const Duration(minutes: 2),
  }) async {
    await ensureInitialized();
    if (Platform.isIOS) {
      return await EmbeddedJvmBridge().invokeMethod(method, args, timeout: timeout);
    }
    return await SidecarBridge().invokeMethod(method, args, timeout: timeout);
  }

  Stream<dynamic> invokeStreamMethod(String method, Map<String, dynamic> args) {
    if (Platform.isIOS) {
      final actualMethod = switch (method) {
        'aniyomiGetVideoListStream' || 'getVideoListStream' => 'getVideoList',
        'csGetVideoListStream' => 'csGetVideoList',
        _ => method,
      };
      final controller = StreamController<dynamic>();
      invokeMethod(actualMethod, args).then((data) {
        if (data is List) {
          for (final item in data) {
            controller.add(item);
          }
        } else if (data != null && data != 'completed') {
          controller.add(data);
        }
        controller.close();
      }).catchError((err, st) {
        controller.addError(err, st);
        controller.close();
      });
      return controller.stream;
    }
    if (isInitialized) {
      return SidecarBridge().invokeStreamMethod(method, args);
    }
    final controller = StreamController<dynamic>();
    ensureInitialized().then((_) {
      SidecarBridge().invokeStreamMethod(method, args).listen(
            controller.add,
            onError: controller.addError,
            onDone: controller.close,
          );
    }).catchError((err, st) {
      controller.addError(err, st);
      controller.close();
    });
    return controller.stream;
  }

  Future<bool> cancelRequest(String id) async {
    if (Platform.isIOS) return false;
    return SidecarBridge().cancelRequest(id);
  }

  void dispose() {
    if (Platform.isIOS) {
      EmbeddedJvmBridge().dispose();
      return;
    }
    SidecarBridge().dispose();
  }

  Future<void> disposeAsync() async {
    if (Platform.isIOS) {
      EmbeddedJvmBridge().dispose();
      return;
    }
    await SidecarBridge().disposeAsync();
  }
}
