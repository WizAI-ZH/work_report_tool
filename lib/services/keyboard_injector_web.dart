/// 非 Windows 平台不支持按键注入，全部退化为不支持。
class KeyboardInjector {
  bool get isSupported => false;

  Future<bool> activateWeWork() async => false;

  Future<bool> pasteAndSend({
    Duration pasteDelay = const Duration(milliseconds: 300),
  }) async =>
      false;

  Future<bool> autoSend() async => false;
}
