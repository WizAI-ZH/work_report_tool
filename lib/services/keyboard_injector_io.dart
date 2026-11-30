import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Windows 端用系统级按键注入完成「粘贴 + 发送」的最后一步。
///
/// 只做两步按键（Ctrl+V、Enter），不碰控件树，比原先的 UIAutomation 方案
/// 简单得多，被风控的概率也低；但仍属于模拟输入，默认关闭，由用户显式开启。
/// 前置条件：调用方已把汇报内容写入剪贴板，且企微已停在目标群聊输入框。
class KeyboardInjector {
  bool get isSupported => Platform.isWindows;

  /// 找到并激活企业微信主窗口。返回是否成功。
  Future<bool> activateWeWork() async {
    if (!Platform.isWindows) {
      return false;
    }
    try {
      final handle = _findWeWorkWindow();
      if (handle == 0) {
        return false;
      }
      _showWindow(handle, 9); // SW_RESTORE
      var activated = _setForegroundWindow(handle) != 0;
      if (!activated) {
        // 前台锁定场景：先按下再抬起 Alt，让当前进程取得前台权限后重试。
        _keybdEvent(_vkMenu, 0);
        _keybdEvent(_vkMenu, _keyUp);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        activated = _setForegroundWindow(handle) != 0;
      }
      if (!activated) {
        return false;
      }
      await Future<void>.delayed(const Duration(milliseconds: 350));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 在当前前台窗口发送 Ctrl+V，随后按 Enter 发送消息。
  /// 调用前必须保证剪贴板已写入内容、企微已聚焦到目标会话输入框。
  Future<bool> pasteAndSend({
    Duration pasteDelay = const Duration(milliseconds: 300),
  }) async {
    if (!Platform.isWindows) {
      return false;
    }
    try {
      _keybdEvent(_vkControl, 0);
      _keybdEvent(_vkV, 0);
      _keybdEvent(_vkV, _keyUp);
      _keybdEvent(_vkControl, _keyUp);
      await Future<void>.delayed(pasteDelay);
      _keybdEvent(_vkReturn, 0);
      _keybdEvent(_vkReturn, _keyUp);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 激活企微并完成粘贴发送。任一步失败返回 false，由调用方回退到手动模式。
  Future<bool> autoSend() async {
    if (!await activateWeWork()) {
      return false;
    }
    return pasteAndSend();
  }

  // ---- FFI ----

  static final _user32 = DynamicLibrary.open('user32.dll');

  static final _enumWindows = _user32.lookupFunction<
      Int32 Function(Pointer<NativeFunction<Int32 Function(IntPtr, IntPtr)>>,
          IntPtr),
      int Function(
          Pointer<NativeFunction<Int32 Function(IntPtr, IntPtr)>>, int)>(
    'EnumWindows',
  );

  static final _isWindowVisible = _user32.lookupFunction<
      Int32 Function(IntPtr),
      int Function(int)>('IsWindowVisible');

  static final _getWindowTextW = _user32.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint16>, Int32),
      int Function(int, Pointer<Uint16>, int)>('GetWindowTextW');

  static final _getClassNameW = _user32.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint16>, Int32),
      int Function(int, Pointer<Uint16>, int)>('GetClassNameW');

  static final _showWindow = _user32.lookupFunction<
      Int32 Function(IntPtr, Int32),
      int Function(int, int)>('ShowWindow');

  static final _setForegroundWindow = _user32.lookupFunction<
      Int32 Function(IntPtr),
      int Function(int)>('SetForegroundWindow');

  static final _keybdEventFn = _user32.lookupFunction<
      Void Function(Uint8, Uint8, Uint32, UintPtr),
      void Function(int, int, int, int)>('keybd_event');

  static void _keybdEvent(int vk, int flags) => _keybdEventFn(vk, 0, flags, 0);

  static const _keyUp = 0x0002;
  static const _vkMenu = 0x12;
  static const _vkControl = 0x11;
  static const _vkV = 0x56;
  static const _vkReturn = 0x0D;

  int _findWeWorkWindow() {
    var found = 0;
    final callback = NativeCallable<Int32 Function(IntPtr, IntPtr)>.isolateLocal(
      (int hwnd, int _) {
        if (found != 0) {
          return 0;
        }
        if (_isWindowVisible(hwnd) == 0) {
          return 1;
        }
        final title = _readWindowText(hwnd);
        final className = _readClassName(hwnd);
        final matched = title.contains('企业微信') ||
            title.toUpperCase().contains('WXWORK') ||
            className.toUpperCase().contains('WXWORK');
        if (matched) {
          found = hwnd;
          return 0;
        }
        return 1;
      },
      exceptionalReturn: 0,
    );
    try {
      _enumWindows(callback.nativeFunction, 0);
    } finally {
      callback.close();
    }
    return found;
  }

  String _readWindowText(int hwnd) {
    final buffer = calloc<Uint16>(512);
    try {
      final length = _getWindowTextW(hwnd, buffer, 512);
      if (length <= 0) {
        return '';
      }
      return buffer.cast<Utf16>().toDartString(length: length);
    } finally {
      calloc.free(buffer);
    }
  }

  String _readClassName(int hwnd) {
    final buffer = calloc<Uint16>(256);
    try {
      final length = _getClassNameW(hwnd, buffer, 256);
      if (length <= 0) {
        return '';
      }
      return buffer.cast<Utf16>().toDartString(length: length);
    } finally {
      calloc.free(buffer);
    }
  }
}
