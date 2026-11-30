import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models/report_models.dart';
import '../services/archive_service.dart';
import '../services/keyboard_injector.dart';

/// 发送设置：归档目录、键盘注入自动发送、定时提醒。
/// 企微官方 API 需要管理员权限，普通成员用不了，所以这里走
/// 「本地归档 + 一键唤起企微（可选键盘注入补最后一步）」的组合。
class SendSettingsPage extends StatefulWidget {
  const SendSettingsPage({
    super.key,
    required this.initial,
    required this.archive,
    required this.injector,
  });

  final SendConfig initial;
  final ArchiveService archive;
  final KeyboardInjector injector;

  @override
  State<SendSettingsPage> createState() => _SendSettingsPageState();
}

class _SendSettingsPageState extends State<SendSettingsPage> {
  late SendConfig _config;
  var _testing = false;

  @override
  void initState() {
    super.initState();
    _config = widget.initial;
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pickDirectory() async {
    try {
      final path =
          await FilePicker.getDirectoryPath(dialogTitle: '选择归档目录');
      if (path == null || path.isEmpty) {
        return;
      }
      setState(() => _config = _config.copyWith(archiveDir: path));
    } catch (error) {
      _snack('选择目录失败：$error');
    }
  }

  Future<void> _pickReminderTime() async {
    final parts = _config.reminderTime.split(':');
    final initial = TimeOfDay(
      hour: int.tryParse(parts.first) ?? 18,
      minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
    );
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      helpText: '选择每日提醒时间',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (picked == null) {
      return;
    }
    final text =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() => _config = _config.copyWith(reminderTime: text));
  }

  Future<void> _testArchive() async {
    setState(() => _testing = true);
    try {
      final path = await widget.archive.resolveDirectory(_config);
      _snack('归档目录可用：$path');
    } catch (error) {
      _snack('归档目录不可用：$error');
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('发送设置'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, _config),
            child: const Text('保存'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('本地归档'),
                  subtitle: const Text('生成汇报后自动写一份 Markdown 到本地目录'),
                  value: _config.archiveEnabled,
                  onChanged: (value) => setState(
                      () => _config = _config.copyWith(archiveEnabled: value)),
                ),
                ListTile(
                  title: const Text('归档目录'),
                  subtitle: Text(
                    _config.archiveDir.trim().isEmpty
                        ? '默认：文档/工作汇报归档'
                        : _config.archiveDir,
                  ),
                  trailing: Wrap(
                    spacing: 4,
                    children: [
                      IconButton(
                        tooltip: '选择目录',
                        onPressed: _pickDirectory,
                        icon: const Icon(Icons.folder_open),
                      ),
                      IconButton(
                        tooltip: '测试目录',
                        onPressed: _testing ? null : _testArchive,
                        icon: _testing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.fact_check_outlined),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('键盘注入自动发送（仅 Windows）'),
                  subtitle: Text(widget.injector.isSupported
                      ? '点击“发送到企微”时自动唤起企微并补上 Ctrl+V + Enter'
                      : '当前平台不支持，只能手动粘贴发送'),
                  value: _config.keyboardAutoSend,
                  onChanged: widget.injector.isSupported
                      ? (value) => setState(() => _config =
                          _config.copyWith(keyboardAutoSend: value))
                      : null,
                ),
                if (widget.injector.isSupported)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '风险提示：这是模拟按键，不是企微官方接口。'
                        '请先把企微切到目标群聊并点开输入框，否则可能粘贴到别处；'
                        '频繁自动发送有被风控的可能，建议只在自己确认后再开启。',
                        style: TextStyle(fontSize: 12, color: Colors.orange),
                      ),
                    ),
                  ),
                SwitchListTile(
                  title: const Text('归档后自动进入发送流程'),
                  subtitle: const Text('归档成功后直接唤起企微，少点一次按钮'),
                  value: _config.autoSendAfterArchive,
                  onChanged: (value) => setState(() => _config =
                      _config.copyWith(autoSendAfterArchive: value)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('每日定时提醒'),
                  subtitle: const Text('应用开着时，到点提醒填写当天汇报'),
                  value: _config.reminderEnabled,
                  onChanged: (value) => setState(() =>
                      _config = _config.copyWith(reminderEnabled: value)),
                ),
                ListTile(
                  enabled: _config.reminderEnabled,
                  title: const Text('提醒时间'),
                  subtitle: Text(_config.reminderTime),
                  trailing: const Icon(Icons.schedule),
                  onTap: _config.reminderEnabled ? _pickReminderTime : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('为什么不做全自动发送？',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  SizedBox(height: 8),
                  Text(
                    '企业微信的群机器人 Webhook 和应用消息 API 都需要管理员在后台创建，'
                    '普通成员拿不到权限。所以这里把“送达”拆成两步：'
                    '先把汇报归档成文件（可指向 OneDrive/网盘同步目录，团队直接可见），'
                    '再一键唤起企微。两者都不依赖管理员权限。',
                    style: TextStyle(fontSize: 13),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
