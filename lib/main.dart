import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models/report_models.dart';
import 'services/ai_service.dart';
import 'services/archive_service.dart';
import 'services/export_service.dart';
import 'services/goal_service.dart';
import 'services/keyboard_injector.dart';
import 'services/report_service.dart';
import 'services/storage_service.dart';
import 'services/summary_service.dart';
import 'services/sync_service.dart';
import 'services/update_service.dart';
import 'services/wechat_service.dart';
import 'ui/goal_page.dart';
import 'ui/history_page.dart';
import 'ui/send_settings_page.dart';
import 'ui/task_board_page.dart';

const _freeApiKeyUrl = 'https://github.com/chatanywhere/GPT_API_free';
const _appName = '威智工作汇报器';
// 注意：此版本号必须与 pubspec.yaml 的 version 字段保持一致！
// 应用内更新检查依赖此值与 GitHub Release 最新 tag 对比，若忘记
// 同步更新，会导致安装新版本后仍误报"发现新版本"。
const _appVersion = '1.3.5';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 把 Flutter 默认的红屏错误改成可读的灰色提示，避免用户看到吓人的堆栈。
  ErrorWidget.builder = (details) {
    debugPrint('ErrorWidget: $details');
    return Material(
      color: const Color(0xfff5f5f5),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48, color: Colors.red),
              const SizedBox(height: 12),
              const Text('界面渲染出错了',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(
                details.exception.toString(),
                style: const TextStyle(fontSize: 12, color: Colors.black54),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  };
  runApp(const WorkReportApp());
}

class WorkReportApp extends StatelessWidget {
  const WorkReportApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: _appName,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff2563eb)),
        useMaterial3: true,
      ),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      locale: const Locale('zh', 'CN'),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _storage = StorageService();
  final _reports = ReportService();
  final _ai = AiService();
  final _wechat = WechatService();
  final _updates = UpdateService();
  final _sync = SyncService();
  final _goals = GoalService();
  final _summary = SummaryService();
  final _archive = ArchiveService();
  final _export = ExportService();
  final _injector = KeyboardInjector();

  final _userController = TextEditingController();
  final _deptController = TextEditingController();
  final _dateController = TextEditingController();
  final _outputController = TextEditingController();
  final _fieldControllers = <String, TextEditingController>{};
  final _compactMoreKey = GlobalKey();

  var _template = ReportService.defaultTemplate;
  var _aiConfig = AiConfig.defaults;
  var _historyTokens = <String>[];
  var _wechatTarget = '文件传输助手';
  var _monthlyGoals = <MonthlyGoal>[];
  var _sendConfig = const SendConfig();
  var _busy = true;
  var _checkingUpdate = false;
  var _draftListenersAttached = false;
  Timer? _reminderTimer;
  String? _lastReminderDate;

  @override
  void initState() {
    super.initState();
    _dateController.text = DateFormat('yyyy-MM-dd').format(DateTime.now());
    _bootstrap();
  }

  @override
  void dispose() {
    _reminderTimer?.cancel();
    _userController.dispose();
    _deptController.dispose();
    _dateController.dispose();
    _outputController.dispose();
    for (final controller in _fieldControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    try {
      await _storage.importLegacyDataIfPresent();
      final template = await _storage.loadTemplate();
      final aiConfig = await _storage.loadAiConfig();
      final draft = await _storage.loadDraft();
      final history = await _storage.loadHistoryTokens();
      final pendingTasks = await _storage.loadPendingTasks();
      final wechatTarget = await _storage.loadWechatTarget();
      final sendConfig = await _storage.loadSendConfig();
      final goals = await _goals.loadForMonth(GoalService.monthKey(DateTime.now()));
      for (final item in template) {
        _fieldControllers.putIfAbsent(item.key, () => TextEditingController());
      }
      final preparedDraft = _reports.rollDraftToTodayIfNeeded(draft);
      _applyDraft(preparedDraft, template);
      // 今日工作为空、或残留着“休息”这类非工作内容时，把最近一次汇报里
      // 进行中的任务带进今日工作，而不是把“休息”当任务、也不是让输入框空着。
      final todayText = _fieldControllers['today_work']?.text.trim() ?? '';
      if ((todayText.isEmpty || _reports.isRestDay(todayText)) &&
          pendingTasks.isNotEmpty) {
        _fieldControllers['today_work']?.text =
            _reports.buildTodaySeed(pendingTasks);
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _template = template;
        _aiConfig = aiConfig;
        _historyTokens = history;
        _wechatTarget = wechatTarget;
        _sendConfig = sendConfig;
        _monthlyGoals = goals;
        _busy = false;
      });
      _attachDraftAutosave();
      _scheduleReminder();
      if (!identical(preparedDraft, draft)) {
        await _saveDraftQuietly();
      }
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) {
          return;
        }
        if (aiConfig.apiKey.trim().isEmpty) {
          await _configureAi(firstTime: true);
        }
        if (mounted) {
          await _checkForUpdates(silent: true);
        }
      });
    } catch (error) {
      for (final item in ReportService.defaultTemplate) {
        _fieldControllers.putIfAbsent(item.key, () => TextEditingController());
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _template = ReportService.defaultTemplate;
        _aiConfig = AiConfig.defaults;
        _historyTokens = [];
        _busy = false;
      });
      _attachDraftAutosave();
      _showSnack('本地数据初始化失败，已使用默认配置');
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (mounted) {
          await _configureAi(firstTime: true);
          if (mounted) {
            await _checkForUpdates(silent: true);
          }
        }
      });
    }
  }

  void _applyDraft(
      Map<String, String> draft, List<ReportTemplateItem> template) {
    _userController.text = draft['user'] ?? _userController.text;
    _deptController.text = draft['department'] ?? _deptController.text;
    _dateController.text = draft['date'] ?? _dateController.text;
    for (final item in template) {
      final value = draft['field_${item.key}'];
      if (value != null) {
        _fieldControllers[item.key]?.text = value;
      }
    }
  }

  void _attachDraftAutosave() {
    if (_draftListenersAttached) {
      return;
    }
    _draftListenersAttached = true;
    _userController.addListener(_onDraftChanged);
    _deptController.addListener(_onDraftChanged);
    _dateController.addListener(_onDraftChanged);
    for (final controller in _fieldControllers.values) {
      controller.addListener(_onDraftChanged);
    }
  }

  void _onDraftChanged() {
    _saveDraftQuietly();
  }

  Future<void> _saveDraftQuietly() async {
    try {
      await _storage.saveDraft({
        'user': _userController.text,
        'department': _deptController.text,
        'date': _dateController.text,
        for (final entry in _fieldControllers.entries)
          'field_${entry.key}': entry.value.text,
      });
    } catch (_) {}
  }

  Future<String?> _generateReport({
    bool copy = false,
    bool allowAutoSend = true,
  }) async {
    final user = _userController.text.trim();
    final department = _deptController.text.trim();
    final date = _dateController.text.trim();
    if (user.isEmpty || department.isEmpty || date.isEmpty) {
      _showSnack('请填写姓名、部门和日期');
      return null;
    }

    final lastTomorrow = await _storage.loadLastTomorrow('${user}_$department');
    final fields = {
      for (final item in _template)
        item.key: _fieldControllers[item.key]?.text.trim() ?? '',
    };
    final record = _reports.buildReport(
      user: user,
      department: department,
      date: date,
      template: _template,
      fields: fields,
      lastTomorrow: lastTomorrow,
    );
    await _storage.saveReport(
        _reports.reportToken(user, department, date), record);
    await _saveParsedTasks(fields, date);
    await _saveDraftQuietly();
    final history = await _storage.loadHistoryTokens();
    _outputController.text = record.report;
    if (copy) {
      await Clipboard.setData(ClipboardData(text: record.report));
    }

    // 本地归档：不依赖企微管理员权限的"送达"路径，可指向网盘同步目录。
    String? archivePath;
    if (_sendConfig.archiveEnabled) {
      try {
        archivePath = await _archive.archive(
          user: user,
          department: department,
          date: date,
          content: record.report,
          config: _sendConfig,
        );
      } catch (error) {
        _showSnack('本地归档失败：$error');
      }
    }
    if (!mounted) {
      return archivePath;
    }
    setState(() => _historyTokens = history);
    final archiveNote = archivePath == null ? '' : '，已归档';
    _showSnack(copy ? '汇报已生成并复制$archiveNote' : '汇报已生成$archiveNote');

    if (allowAutoSend &&
        _sendConfig.archiveEnabled &&
        _sendConfig.autoSendAfterArchive) {
      await _deliverReport(record.report, archivePath: archivePath);
    }
    return archivePath;
  }

  Future<void> _copyOutput() async {
    final text = _outputController.text.trim();
    if (text.isEmpty) {
      _showSnack('没有可复制的汇报内容');
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    _showSnack('已复制到剪贴板');
  }

  Future<void> _saveParsedTasks(Map<String, String> fields, String date) async {
    for (final value in fields.values) {
      for (final line in value.split('\n')) {
        final task = _reports.parseTaskInput(line);
        if (task != null) {
          final name = task['name']?.trim() ?? '';
          final rawProgress = task['progress']?.trim() ?? '';
          final progress =
              RegExp(r'^\d{1,3}%$').hasMatch(rawProgress) ? rawProgress : '';
          final planned = task['planned']?.trim() ?? '';
          if (name.isEmpty ||
              (_isCompleteProgress(rawProgress) && planned.isEmpty)) {
            continue;
          }
          await _storage.addTask(
            name: name,
            progress: progress,
            completed: task['completed']?.trim() ?? '',
            planned: planned,
            createdAt: date,
          );
        }
      }
    }
  }

  bool _isCompleteProgress(String progress) {
    final normalized = progress.replaceAll(RegExp(r'\s+'), '');
    return normalized == '100%' ||
        normalized == '预计100%' ||
        normalized == '预计完成100%';
  }


  Future<void> _sendToWechat() async {
    final archivePath = await _generateReport(allowAutoSend: false);
    await _deliverReport(_outputController.text.trim(), archivePath: archivePath);
  }

  /// 把已经生成好的汇报送出去：复制 → 归档提示 → 自动发送 / 手动回退。
  /// 与 [_generateReport] 分离，避免"归档后自动发送"时重复生成一次。
  Future<void> _deliverReport(String report, {String? archivePath}) async {
    if (report.isEmpty) {
      _showSnack('汇报内容为空，无法发送');
      return;
    }
    final archiveNote = archivePath == null ? '' : '（已归档）';

    // Android 首次使用需开启无障碍服务，否则无法自动操作企微。
    if (Platform.isAndroid) {
      final enabled = await _wechat.isAccessibilityEnabled();
      if (!enabled) {
        if (!mounted) return;
        final agreed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('需要无障碍权限'),
            content: const Text(
                '自动发送到企业微信需要开启无障碍服务权限。点击"去开启"后，'
                '在系统设置里找到"威智工作汇报器自动发送"并打开。'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('去开启')),
            ],
          ),
        );
        if (agreed == true) {
          await _wechat.openAccessibilitySettings();
        }
        _showSnack('开启无障碍权限后，再次点击"发送到企微"即可自动发送');
        return;
      }

      final status = await _wechat.sendToEnterpriseWechatWithStatus(
        message: report,
        groupName: _wechatTarget,
      );
      switch (status) {
        case 'sent':
          _showSnack('已发送到企微“$_wechatTarget”$archiveNote');
          break;
        case 'manual':
          _showSnack('已打开企微并复制汇报内容，请切换到企微粘贴发送$archiveNote');
          break;
        case 'no_accessibility':
          _showSnack('未开启无障碍权限，请在系统设置中开启后重试');
          break;
        default:
          final reason = _explainSendStatus(status);
          _showSnack('发送失败：$reason（内容已复制到剪贴板，可手动粘贴）');
      }
      return;
    }

    // 桌面端：先复制内容，再按设置决定是否用键盘注入补最后一步。
    await Clipboard.setData(ClipboardData(text: report));
    if (_injector.isSupported && _sendConfig.keyboardAutoSend) {
      final sent = await _injector.autoSend();
      if (sent) {
        _showSnack('已唤起企微并自动发送$archiveNote');
        return;
      }
      _showSnack('自动发送没成功（企微窗口未就绪），已复制内容，请手动粘贴发送$archiveNote');
      return;
    }

    final status = await _wechat.sendToEnterpriseWechatWithStatus(
      message: report,
      groupName: _wechatTarget,
    );
    switch (status) {
      case 'sent':
        _showSnack('已发送到企微“$_wechatTarget”$archiveNote');
        break;
      case 'manual':
        _showSnack('已打开企微并复制汇报内容，请切换到企微粘贴发送$archiveNote');
        break;
      case 'no_accessibility':
        _showSnack('未开启无障碍权限，请在系统设置中开启后重试');
        break;
      default:
        // 把具体失败原因显示出来，方便定位（对应 WeWorkAccessibilityService 的状态码）
        final reason = _explainSendStatus(status);
        _showSnack('发送失败：$reason（内容已复制到剪贴板，可手动粘贴）');
    }
  }

  /// 把无障碍服务返回的状态码翻译成用户可读的中文原因。
  String _explainSendStatus(String status) {
    switch (status) {
      case 'timeout':
        return '等待企微响应超时';
      case 'no_home':
        return '无法回到企微主界面';
      case 'no_wework':
        return '未找到企业微信';
      case 'no_search_entry':
        return '找不到搜索入口';
      case 'no_search_box':
        return '点击搜索后未出现搜索输入框';
      case 'no_group_result':
        return '搜索结果中找不到目标群“$_wechatTarget”';
      case 'no_input_box':
        return '进入群聊后找不到消息输入框';
      case 'no_chat_page':
        return '点击搜索结果后未进入群聊页面';
      case 'no_send_button':
        return '找不到发送按钮';
      case 'failed':
        return '未知错误';
      default:
        return status.startsWith('error:') ? '程序异常：${status.substring(6)}' : status;
    }
  }

  Future<void> _configureWechatTarget() async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) => _WechatTargetDialog(initial: _wechatTarget),
    );
    if (result == null) {
      return;
    }
    await _storage.saveWechatTarget(result);
    if (!mounted) {
      return;
    }
    setState(() => _wechatTarget = result);
    _showSnack('企微发送群已保存');
  }

  Future<void> _loadMonthlyGoals() async {
    final date = _selectedReportDate() ?? DateTime.now();
    final goals = await _goals.loadForDate(date);
    if (!mounted) {
      return;
    }
    setState(() => _monthlyGoals = goals);
  }

  List<MonthlySubGoal> _activeSubGoals() => [
        for (final goal in _monthlyGoals)
          ...goal.subGoals.where((sub) => !sub.isDone && sub.title.trim().isNotEmpty),
      ];

  Future<void> _openGoalPage() async {
    final month = GoalService.monthKey(_selectedReportDate() ?? DateTime.now());
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) =>
            MonthlyGoalPage(service: _goals, initialMonth: month),
      ),
    );
    await _loadMonthlyGoals();
  }

  Future<void> _openTaskBoard() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => TaskBoardPage(storage: _storage),
      ),
    );
  }

  Future<void> _openHistoryPage() async {
    final month = GoalService.monthKey(_selectedReportDate() ?? DateTime.now());
    final record = await Navigator.of(context).push<ReportRecord>(
      MaterialPageRoute(
        builder: (context) => HistoryPage(
          summary: _summary,
          goals: _goals,
          exportService: _export,
          initialMonth: month,
          keywordSeed: _userController.text.trim(),
        ),
      ),
    );
    if (record == null || !mounted) {
      return;
    }
    _applyHistoryRecord(record);
    await _saveDraftQuietly();
    _showSnack('历史记录已应用到当前编辑');
  }

  Future<void> _openSendSettings() async {
    final config = await Navigator.of(context).push<SendConfig>(
      MaterialPageRoute(
        builder: (context) => SendSettingsPage(
          initial: _sendConfig,
          archive: _archive,
          injector: _injector,
        ),
      ),
    );
    if (config == null) {
      return;
    }
    await _storage.saveSendConfig(config);
    if (!mounted) {
      return;
    }
    setState(() => _sendConfig = config);
    _scheduleReminder();
    _showSnack('发送设置已保存');
  }

  /// 把月度子目标一键带入今日工作，让日报和月度目标对齐。
  void _appendSubGoal(MonthlySubGoal sub) {
    final controller = _fieldControllers['today_work'];
    if (controller == null) {
      _showSnack('当前模板没有“今日工作完成情况”字段');
      return;
    }
    final title = sub.title.trim();
    if (title.isEmpty) {
      return;
    }
    // 按任务名判断是否已带入，避免“空天课程优化”被“空天课程优化二期”误判成已存在。
    final existingNames = _parseTemplateRows(controller.text)
        .map((row) => row.name.trim())
        .where((name) => name.isNotEmpty);
    if (existingNames.any((name) =>
        name == title || name.contains(title) || title.contains(name))) {
      _showSnack('“$title”已经在今日工作里了');
      return;
    }
    // 子目标没写进度时不补 0%，避免恒常性工作被凭空加上进度。
    final progress = sub.progress.trim();
    final line = progress.isEmpty
        ? '$title（待补充今日进展）'
        : '$title（$progress，待补充今日进展）';
    final currentText = controller.text.trimRight();
    controller.text = currentText.isEmpty ? line : '$currentText\n$line';
    _saveDraftQuietly();
    _showSnack('已带入“$title”，记得把进展补完整');
  }

  /// 每日定时提醒：只提醒一次，且当天已生成汇报就不再打扰。
  void _scheduleReminder() {
    _reminderTimer?.cancel();
    if (!_sendConfig.reminderEnabled) {
      return;
    }
    _reminderTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _checkReminder(),
    );
  }

  Future<void> _checkReminder() async {
    if (!mounted || !_sendConfig.reminderEnabled) {
      return;
    }
    final now = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(now);
    if (_lastReminderDate == today) {
      return;
    }
    final parts = _sendConfig.reminderTime.split(':');
    final hour = int.tryParse(parts.first) ?? 18;
    final minute = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
    final target = DateTime(now.year, now.month, now.day, hour, minute);
    if (now.isBefore(target)) {
      return;
    }
    final tokens = await _storage.loadHistoryTokens();
    _lastReminderDate = today;
    if (tokens.any((token) => token.contains(today))) {
      return;
    }
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('提醒：今天的汇报还没生成，花一分钟完成它吧'),
        duration: const Duration(seconds: 12),
        action: SnackBarAction(
          label: '立即生成',
          onPressed: () => _generateReport(),
        ),
      ),
    );
  }

  Future<void> _showHistory() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          itemCount: _historyTokens.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final token = _historyTokens[index];
            return ListTile(
              leading: const Icon(Icons.history),
              title: Text(token, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () async {
                final record = await _storage.loadHistoryDetail(token);
                if (!mounted || record == null) {
                  return;
                }
                final shouldApply =
                    await _showHistoryRecordPreview(token, record);
                if (!mounted || shouldApply != true) {
                  return;
                }
                _applyHistoryRecord(record);
                await _saveDraftQuietly();
                if (!sheetContext.mounted) {
                  return;
                }
                Navigator.of(sheetContext).pop();
                _showSnack('历史记录已应用到当前编辑');
              },
            );
          },
        ),
      ),
    );
  }

  void _applyHistoryRecord(ReportRecord record) {
    _userController.text = record.user;
    _deptController.text = record.department;
    _dateController.text = record.date;
    for (final entry in record.fields.entries) {
      _fieldControllers[entry.key]?.text = entry.value;
    }
    _outputController.text = record.report;
  }

  Future<bool?> _showHistoryRecordPreview(
      String token, ReportRecord record) async {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(token, maxLines: 1, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 640,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 520),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      Chip(label: Text(record.user)),
                      Chip(label: Text(record.department)),
                      Chip(label: Text(record.date)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    record.report.trim().isEmpty
                        ? '这条历史记录没有保存汇报正文。'
                        : record.report,
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: record.report));
              if (dialogContext.mounted) {
                Navigator.pop(dialogContext, false);
              }
              _showSnack('历史记录内容已复制');
            },
            child: const Text('复制内容'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('应用到当前编辑'),
          ),
        ],
      ),
    );
  }

  Future<void> _showSyncTools() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('导入与同步'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.upload_file),
                title: const Text('导出同步文件'),
                subtitle: const Text('包含当前草稿和历史记录'),
                onTap: () {
                  Navigator.pop(dialogContext);
                  _exportSyncFile();
                },
              ),
              ListTile(
                leading: const Icon(Icons.file_open),
                title: const Text('导入同步文件'),
                subtitle: const Text('支持 .wizsync.json 和历史 JSON'),
                onTap: () {
                  Navigator.pop(dialogContext);
                  _importSyncFile();
                },
              ),
              ListTile(
                leading: const Icon(Icons.qr_code_2),
                title: const Text('生成同步二维码'),
                subtitle: const Text('仅同步当前编辑内容'),
                onTap: () {
                  Navigator.pop(dialogContext);
                  _showDraftQr();
                },
              ),
              ListTile(
                leading: const Icon(Icons.qr_code_scanner),
                title: const Text('扫码导入'),
                subtitle: const Text('读取电脑端生成的草稿二维码'),
                onTap: () {
                  Navigator.pop(dialogContext);
                  _scanDraftQr();
                },
              ),
              ListTile(
                leading: const Icon(Icons.content_paste),
                title: const Text('从剪贴板导入汇报'),
                subtitle: const Text('粘贴已生成汇报文本'),
                onTap: () {
                  Navigator.pop(dialogContext);
                  _importFromClipboard();
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('关闭')),
        ],
      ),
    );
  }

  SyncDraft _currentSyncDraft() {
    return SyncDraft(
      user: _userController.text.trim(),
      department: _deptController.text.trim(),
      date: _dateController.text.trim(),
      fields: {
        for (final entry in _fieldControllers.entries)
          entry.key: entry.value.text,
      },
      report: _outputController.text,
    );
  }

  Future<List<ReportRecord>> _loadAllHistoryRecords() async {
    final records = <ReportRecord>[];
    for (final token in await _storage.loadHistoryTokens()) {
      final record = await _storage.loadHistoryDetail(token);
      if (record != null) {
        records.add(record);
      }
    }
    return records;
  }

  Future<void> _exportSyncFile() async {
    try {
      final document = SyncDocument(
        kind: 'full',
        draft: _currentSyncDraft(),
        history: await _loadAllHistoryRecords(),
        appVersion: _appVersion,
        createdAt: DateTime.now(),
      );
      final now = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final fileName = 'WizWorkReportSync_$now.wizsync.json';
      final savedPath = await FilePicker.saveFile(
        dialogTitle: '保存同步文件',
        fileName: fileName,
        bytes: Uint8List.fromList(utf8.encode(_sync.encodeDocument(document))),
      );
      if (!mounted) {
        return;
      }
      _showSnack(savedPath == null ? '已取消导出' : '同步文件已导出');
    } catch (error) {
      if (mounted) {
        _showSnack('导出同步文件失败：$error');
      }
    }
  }

  Future<void> _importSyncFile() async {
    try {
      final result = await FilePicker.pickFiles(
        dialogTitle: '选择同步文件',
        type: FileType.custom,
        allowedExtensions: ['json', 'wizsync'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) {
        return;
      }
      final bytes = result.files.single.bytes;
      if (bytes == null || bytes.isEmpty) {
        throw const FormatException('未读取到文件内容');
      }
      await _importRawSyncContent(utf8.decode(bytes));
    } catch (error) {
      if (mounted) {
        _showSnack('导入失败：$error');
      }
    }
  }

  Future<void> _importFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _showSnack('剪贴板没有可导入的文本');
      return;
    }
    try {
      await _importRawSyncContent(text);
    } catch (error) {
      if (mounted) {
        _showSnack('导入失败：$error');
      }
    }
  }

  Future<void> _importRawSyncContent(String raw) async {
    final result = _sync.importAny(raw, template: _template);
    await _applySyncImport(result);
  }

  Future<void> _applySyncImport(SyncImportResult result) async {
    for (final key in result.draft.fields.keys) {
      _fieldControllers.putIfAbsent(key, () {
        final controller = TextEditingController();
        if (_draftListenersAttached) {
          controller.addListener(_onDraftChanged);
        }
        return controller;
      });
    }
    _userController.text = result.draft.user;
    _deptController.text = result.draft.department;
    _dateController.text = result.draft.date;
    for (final entry in result.draft.fields.entries) {
      _fieldControllers[entry.key]?.text = entry.value;
    }
    _outputController.text = result.draft.report;
    await _storage.saveImportedHistory(
      result.history,
      (record) =>
          _reports.reportToken(record.user, record.department, record.date),
    );
    await _saveDraftQuietly();
    final history = await _storage.loadHistoryTokens();
    if (!mounted) {
      return;
    }
    setState(() => _historyTokens = history);
    final suffix =
        result.history.isEmpty ? '' : '，已合并 ${result.history.length} 条历史';
    _showSnack('${result.message}$suffix');
  }

  Future<void> _showDraftQr() async {
    try {
      final qrValue = _sync.encodeQrDraft(_currentSyncDraft(), _appVersion);
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('同步二维码'),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                QrImageView(data: qrValue, size: 260),
                const SizedBox(height: 12),
                const Text('手机端点击“扫码导入”读取当前编辑内容'),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭')),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        _showSnack('$error');
      }
    }
  }

  Future<void> _scanDraftQr() async {
    var captured = false;
    String? rawValue;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('扫码导入'),
        content: SizedBox(
          width: 360,
          height: 420,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: MobileScanner(
              onDetect: (capture) {
                if (captured) {
                  return;
                }
                String? value;
                for (final barcode in capture.barcodes) {
                  if (barcode.rawValue != null) {
                    value = barcode.rawValue;
                    break;
                  }
                }
                if (value == null) {
                  return;
                }
                captured = true;
                rawValue = value;
                Navigator.pop(context);
              },
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
        ],
      ),
    );
    if (rawValue == null) {
      return;
    }
    try {
      await _importRawSyncContent(rawValue!);
    } catch (error) {
      if (mounted) {
        _showSnack('扫码导入失败：$error');
      }
    }
  }

  Future<void> _editTemplate() async {
    final controller = TextEditingController(
        text: _template.map((item) => '${item.title}|${item.key}').join('\n'));
    final result = await showDialog<List<ReportTemplateItem>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('模板定制'),
        content: SizedBox(
          width: 560,
          child: TextField(
            controller: controller,
            minLines: 8,
            maxLines: 14,
            decoration: const InputDecoration(
                helperText: '每行格式：标题|字段key', border: OutlineInputBorder()),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              final items = controller.text
                  .split('\n')
                  .map((line) => line.trim())
                  .where((line) => line.isNotEmpty)
                  .map((line) {
                    final parts = line.split('|');
                    if (parts.length < 2) {
                      return null;
                    }
                    return ReportTemplateItem(
                        title: parts.first.trim(), key: parts[1].trim());
                  })
                  .whereType<ReportTemplateItem>()
                  .toList();
              if (items.isNotEmpty) {
                Navigator.pop(context, items);
              }
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null) {
      return;
    }
    await _storage.saveTemplate(result);
    for (final item in result) {
      _fieldControllers.putIfAbsent(item.key, () {
        final controller = TextEditingController();
        if (_draftListenersAttached) {
          controller.addListener(_onDraftChanged);
        }
        return controller;
      });
    }
    if (!mounted) {
      return;
    }
    setState(() => _template = result);
    _showSnack('模板已保存');
  }

  Future<void> _configureAi({bool firstTime = false}) async {
    final result = await showDialog<AiConfig>(
      context: context,
      builder: (context) => _AiConfigDialog(
          initialConfig: _aiConfig, ai: _ai, firstTime: firstTime),
    );
    if (result == null) {
      return;
    }
    try {
      await _storage.saveAiConfig(result);
      if (!mounted) {
        return;
      }
      setState(() => _aiConfig = result);
      _showSnack('AI 配置已保存');
    } catch (error) {
      if (!mounted) {
        return;
      }
      _showSnack('AI 配置保存失败：$error');
    }
  }

  DateTime? _selectedReportDate() {
    try {
      return DateFormat('yyyy-MM-dd').parseStrict(_dateController.text.trim());
    } catch (_) {
      return null;
    }
  }

  Future<void> _pickReportDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedReportDate() ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 5),
      helpText: '选择汇报日期',
      cancelText: '取消',
      confirmText: '确定',
      locale: const Locale('zh', 'CN'),
    );
    if (picked == null) {
      return;
    }
    _dateController.text = DateFormat('yyyy-MM-dd').format(picked);
    // 汇报日期跨月时，子目标也要跟着换月。
    await _loadMonthlyGoals();
  }

  bool _tomorrowMayBeRestDay() {
    final date = _selectedReportDate();
    if (date == null) {
      return false;
    }
    final tomorrow = date.add(const Duration(days: 1));
    return tomorrow.weekday == DateTime.saturday ||
        tomorrow.weekday == DateTime.sunday;
  }

  Future<bool> _confirmTomorrowRestDay() async {
    final date = _selectedReportDate();
    final tomorrow = date?.add(const Duration(days: 1));
    final tomorrowText =
        tomorrow == null ? '明天' : DateFormat('yyyy-MM-dd').format(tomorrow);
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认明日计划'),
        content: Text('$tomorrowText 可能是休息日，是否将“明日工作计划”填写为休息？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('继续生成建议')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('填写休息')),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _aiSuggest() async {
    final today = _fieldControllers['today_work']?.text.trim() ?? '';
    var tomorrow = _fieldControllers['tomorrow_plan']?.text.trim() ?? '';
    if (today.isEmpty && tomorrow.isEmpty) {
      _showSnack('请先填写今日工作或明日计划');
      return;
    }
    final tomorrowMayBeRestDay = _tomorrowMayBeRestDay();
    if (tomorrow.isEmpty && tomorrowMayBeRestDay) {
      final useRest = await _confirmTomorrowRestDay();
      if (!mounted) {
        return;
      }
      if (useRest) {
        tomorrow = '休息';
        _fieldControllers['tomorrow_plan']?.text = tomorrow;
        await _saveDraftQuietly();
      }
    }
    setState(() => _busy = true);
    late final _SuggestionPayload payload;
    try {
      payload = await _requestAiSuggestion(
        today: today,
        tomorrow: tomorrow,
        tomorrowMayBeRestDay: tomorrowMayBeRestDay,
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
    if (!mounted) {
      return;
    }
    final accepted = await showDialog<String>(
      context: context,
      builder: (context) => _AiSuggestionDialog(
        initialPayload: payload,
        onRegenerate: (feedback) => _requestAiSuggestion(
          today: today,
          tomorrow: tomorrow,
          tomorrowMayBeRestDay: tomorrowMayBeRestDay,
          feedback: feedback,
        ),
      ),
    );
    if (accepted != null && mounted) {
      _applySuggestion(accepted);
    }
  }

  /// 走结构化生成：AI 输出 JSON → 本地解析 → 格式校验 → 不合格带着问题重试。
  /// 最终仍不合格时退化为本地整理，并把遗留问题原样告诉用户。
  Future<_SuggestionPayload> _requestAiSuggestion({
    required String today,
    required String tomorrow,
    required bool tomorrowMayBeRestDay,
    String feedback = '',
  }) async {
    final outcome = await _ai.generateStructured(
      config: _aiConfig,
      todayContent: today,
      tomorrowContent: tomorrow,
      reportDate: _dateController.text.trim(),
      tomorrowMayBeRestDay: tomorrowMayBeRestDay,
      userFeedback: feedback,
      monthlyGoals: _monthlyGoals,
    );
    final report = outcome.report;
    final text = '1、今日工作完成情况：\n${report.todayText()}\n'
        '\n2、明日工作计划：\n${report.tomorrowText()}';
    final notice = outcome.fromLocalFallback
        ? '已使用本地整理结果（AI 重试 ${outcome.attempts} 次仍未通过格式校验）'
        : outcome.attempts <= 1
            ? '一次通过格式校验'
            : '第 ${outcome.attempts} 次生成通过格式校验';
    return _SuggestionPayload(
      text: text,
      issues: outcome.unresolvedIssues,
      notice: notice,
    );
  }

  void _applySuggestion(String suggestion) {
    final todayMatch =
        RegExp(r'1[、.]今日工作完成情况[；:]?\s*([\s\S]*?)(?=2[、.]明日工作计划|$)')
            .firstMatch(suggestion);
    final tomorrowMatch =
        RegExp(r'2[、.]明日工作计划[；:]?\s*([\s\S]*)').firstMatch(suggestion);
    if (todayMatch != null) {
      _fieldControllers['today_work']?.text =
          _reports.cleanSuggestedSection(todayMatch.group(1)!);
    }
    if (tomorrowMatch != null) {
      _fieldControllers['tomorrow_plan']?.text =
          _reports.cleanSuggestedSection(tomorrowMatch.group(1)!);
    }
    _showSnack('建议已应用');
  }

  void _clearInputs() {
    for (final controller in _fieldControllers.values) {
      controller.clear();
    }
    _outputController.clear();
    _saveDraftQuietly();
    _showSnack('已清空工作内容');
  }

  void _showSnack(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _checkForUpdates({bool silent = false}) async {
    if (_checkingUpdate) {
      return;
    }
    setState(() => _checkingUpdate = true);
    try {
      final update = await _updates.fetchLatest(currentVersion: _appVersion);
      if (!mounted) {
        return;
      }
      if (update == null) {
        if (!silent) {
          _showSnack('当前已是最新版本');
        }
        return;
      }
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('发现新版本 v${update.version}'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('当前版本：v$_appVersion'),
                const SizedBox(height: 8),
                Text('安装包：${update.assetName}'),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    child: Text(
                      update.notes.trim().isEmpty
                          ? '暂无更新说明。'
                          : update.notes.trim(),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(_updates.installPrompt()),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('稍后'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(context, true),
              icon: const Icon(Icons.system_update_alt),
              label: const Text('更新'),
            ),
          ],
        ),
      );
      if (accepted == true && mounted) {
        await _installUpdate(update);
      }
    } catch (error) {
      if (mounted && !silent) {
        _showSnack('$error');
      }
    } finally {
      if (mounted) {
        setState(() => _checkingUpdate = false);
      }
    }
  }

  Future<void> _installUpdate(UpdateInfo update) async {
    final progress = ValueNotifier<_UpdateInstallProgress>(
      const _UpdateInstallProgress(null, '准备下载更新...'),
    );
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _UpdateProgressDialog(progress: progress),
    ));
    try {
      final result = await _updates.downloadAndInstall(
        update,
        onProgress: (value, message) {
          progress.value = _UpdateInstallProgress(value, message);
        },
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context, rootNavigator: true).pop();
      switch (result) {
        case 'install_started':
          _showSnack('安装包已下载，请在系统安装页确认更新');
        case 'installer_started':
          _showSnack('安装包已下载并启动，请按提示完成安装');
        case 'downloaded_only':
          _showSnack('安装包已下载，请在打开的位置手动运行安装');
        case 'unknown_sources':
          _showSnack('已打开安装权限设置，允许后请回到应用重新点击更新');
        case 'unsupported_platform':
          _showSnack('当前平台暂不支持自动安装，请手动下载更新');
        default:
          _showSnack('无法自动打开安装包，请到 Release 页面手动下载');
      }
    } catch (error) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        _showSnack('更新失败：$error');
      }
    } finally {
      progress.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 900;
    final compactTopBar = width < 700;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        titleSpacing: compactTopBar ? 12 : null,
        title: compactTopBar
            ? _compactTitleBar()
            : const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_appName, maxLines: 1, overflow: TextOverflow.visible),
                  Text('v$_appVersion', style: TextStyle(fontSize: 12)),
                ],
              ),
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        actions: compactTopBar ? const [] : _wideAppBarActions(),
      ),
      body: _busy
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _HeaderFields(
                    userController: _userController,
                    deptController: _deptController,
                    dateController: _dateController,
                    onPickDate: _pickReportDate,
                  ),
                  const SizedBox(height: 16),
                  if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                            child: _InputFields(
                                template: _template,
                                controllers: _fieldControllers,
                                subGoals: _activeSubGoals(),
                                onPickSubGoal: _appendSubGoal,
                                onManageGoals: _openGoalPage)),
                        const SizedBox(width: 16),
                        Expanded(
                            child: _OutputField(controller: _outputController)),
                      ],
                    )
                  else ...[
                    _InputFields(
                        template: _template,
                        controllers: _fieldControllers,
                        subGoals: _activeSubGoals(),
                        onPickSubGoal: _appendSubGoal,
                        onManageGoals: _openGoalPage),
                    const SizedBox(height: 16),
                    _OutputField(controller: _outputController),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                          onPressed: _sendToWechat,
                          icon: const Icon(Icons.send_outlined),
                          label: const Text('发送到企微')),
                      OutlinedButton.icon(
                          onPressed: _aiSuggest,
                          icon: const Icon(Icons.lightbulb_outline),
                          label: const Text('AI 建议')),
                      FilledButton.icon(
                          onPressed: () => _generateReport(),
                          icon: const Icon(Icons.article_outlined),
                          label: const Text('生成汇报')),
                      OutlinedButton.icon(
                          onPressed: _copyOutput,
                          icon: const Icon(Icons.copy),
                          label: const Text('复制')),
                      TextButton.icon(
                          onPressed: _clearInputs,
                          icon: const Icon(Icons.cleaning_services_outlined),
                          label: const Text('清空')),
                    ],
                  ),
                ],
              ),
            ),
    );
  }

  List<Widget> _wideAppBarActions() => [
        TextButton.icon(
            onPressed:
                _checkingUpdate ? null : () => _checkForUpdates(silent: false),
            icon: _checkingUpdate
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.system_update_alt),
            label: const Text('更新')),
        TextButton.icon(
            onPressed: _configureAi,
            icon: const Icon(Icons.settings_suggest_outlined),
            label: const Text('AI')),
        TextButton.icon(
            onPressed: _configureWechatTarget,
            icon: const Icon(Icons.forum_outlined),
            label: const Text('企微')),
        TextButton.icon(
            onPressed: _openGoalPage,
            icon: const Icon(Icons.flag_outlined),
            label: const Text('目标')),
        TextButton.icon(
            onPressed: _openTaskBoard,
            icon: const Icon(Icons.view_kanban_outlined),
            label: const Text('看板')),
        TextButton.icon(
            onPressed: _openHistoryPage,
            icon: const Icon(Icons.insights_outlined),
            label: const Text('统计')),
        PopupMenuButton<_TopBarMenuAction>(
          tooltip: '更多',
          onSelected: _handleMenuAction,
          itemBuilder: (context) => _moreMenuItems(),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(Icons.more_horiz),
                SizedBox(width: 4),
                Text('更多'),
              ],
            ),
          ),
        ),
      ];

  Future<void> _handleMenuAction(_TopBarMenuAction action) async {
    switch (action) {
      case _TopBarMenuAction.ai:
        await _configureAi();
      case _TopBarMenuAction.wechat:
        await _configureWechatTarget();
      case _TopBarMenuAction.sync:
        await _showSyncTools();
      case _TopBarMenuAction.template:
        await _editTemplate();
      case _TopBarMenuAction.history:
        await _showHistory();
      case _TopBarMenuAction.goals:
        await _openGoalPage();
      case _TopBarMenuAction.board:
        await _openTaskBoard();
      case _TopBarMenuAction.stats:
        await _openHistoryPage();
      case _TopBarMenuAction.sendSettings:
        await _openSendSettings();
    }
  }

  /// 弹层菜单项统一用 Row 而不是 ListTile：
  /// ListTile 即使 onTap 为空也会吞掉点击，导致 PopupMenuItem 收不到选择事件。
  PopupMenuItem<_TopBarMenuAction> _menuItem(
    _TopBarMenuAction value,
    IconData icon,
    String label, {
    bool enabled = true,
  }) {
    return PopupMenuItem<_TopBarMenuAction>(
      value: value,
      enabled: enabled,
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Text(label),
        ],
      ),
    );
  }

  List<PopupMenuEntry<_TopBarMenuAction>> _moreMenuItems() => [
        _menuItem(_TopBarMenuAction.sync, Icons.sync, '同步'),
        _menuItem(_TopBarMenuAction.template, Icons.tune, '模板'),
        _menuItem(_TopBarMenuAction.history, Icons.history, '历史',
            enabled: _historyTokens.isNotEmpty),
        _menuItem(_TopBarMenuAction.sendSettings, Icons.send_outlined, '发送设置'),
      ];

  Widget _compactTitleBar() => Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_appName, maxLines: 1, overflow: TextOverflow.visible),
                Text('v$_appVersion', style: TextStyle(fontSize: 12)),
              ],
            ),
          ),
          ..._compactAppBarActions(),
        ],
      );

  List<Widget> _compactAppBarActions() => [
        IconButton(
          tooltip: '检查更新',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 42, height: 48),
          onPressed:
              _checkingUpdate ? null : () => _checkForUpdates(silent: false),
          icon: _checkingUpdate
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.system_update_alt),
        ),
        IconButton(
          key: _compactMoreKey,
          tooltip: '更多',
          icon: const Icon(Icons.more_vert),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 42, height: 48),
          onPressed: _showCompactTopBarMenu,
        ),
      ];

  Future<void> _showCompactTopBarMenu() async {
    final menuContext = _compactMoreKey.currentContext;
    if (menuContext == null) {
      return;
    }
    final button = menuContext.findRenderObject() as RenderBox;
    final overlay =
        Overlay.of(menuContext).context.findRenderObject() as RenderBox;
    final topLeft = button.localToGlobal(Offset.zero, ancestor: overlay);
    final bottomRight = button
        .localToGlobal(button.size.bottomRight(Offset.zero), ancestor: overlay);
    final selected = await showMenu<_TopBarMenuAction>(
      context: menuContext,
      position: RelativeRect.fromRect(
        Rect.fromPoints(topLeft, bottomRight),
        Offset.zero & overlay.size,
      ),
      items: [
        _menuItem(
            _TopBarMenuAction.ai, Icons.settings_suggest_outlined, 'AI'),
        _menuItem(_TopBarMenuAction.wechat, Icons.forum_outlined, '企微'),
        _menuItem(_TopBarMenuAction.goals, Icons.flag_outlined, '月度目标'),
        _menuItem(
            _TopBarMenuAction.board, Icons.view_kanban_outlined, '任务看板'),
        _menuItem(
            _TopBarMenuAction.stats, Icons.insights_outlined, '历史与统计'),
        _menuItem(_TopBarMenuAction.sync, Icons.sync, '同步'),
        _menuItem(_TopBarMenuAction.template, Icons.tune, '模板'),
        _menuItem(_TopBarMenuAction.history, Icons.history, '历史',
            enabled: _historyTokens.isNotEmpty),
        _menuItem(
            _TopBarMenuAction.sendSettings, Icons.send_outlined, '发送设置'),
      ],
    );
    if (selected == null) {
      return;
    }
    await _handleMenuAction(selected);
  }
}

enum _TopBarMenuAction {
  ai,
  wechat,
  sync,
  template,
  history,
  goals,
  board,
  stats,
  sendSettings,
}

class _UpdateInstallProgress {
  const _UpdateInstallProgress(this.progress, this.message);

  final double? progress;
  final String message;
}

class _UpdateProgressDialog extends StatelessWidget {
  const _UpdateProgressDialog({required this.progress});

  final ValueNotifier<_UpdateInstallProgress> progress;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('正在更新'),
        content: ValueListenableBuilder<_UpdateInstallProgress>(
          valueListenable: progress,
          builder: (context, value, _) {
            final percent = value.progress == null
                ? ''
                : '${(value.progress!.clamp(0, 1) * 100).toStringAsFixed(0)}%';
            return SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(value: value.progress),
                  const SizedBox(height: 12),
                  Text(value.message),
                  if (percent.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(percent,
                        style: Theme.of(context).textTheme.titleSmall),
                  ],
                  const SizedBox(height: 12),
                  const Text('下载完成后会自动启动安装流程，请按系统提示确认。'),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _AiConfigDialog extends StatefulWidget {
  const _AiConfigDialog({
    required this.initialConfig,
    required this.ai,
    required this.firstTime,
  });

  final AiConfig initialConfig;
  final AiService ai;
  final bool firstTime;

  @override
  State<_AiConfigDialog> createState() => _AiConfigDialogState();
}

class _AiConfigDialogState extends State<_AiConfigDialog> {
  late final TextEditingController _apiKey;
  late final TextEditingController _apiUrl;
  late final TextEditingController _model;
  late List<String> _models;
  var _loadingModels = false;
  var _testingConnection = false;
  var _hideApiKey = true;
  OverlayEntry? _toastEntry;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    _apiKey = TextEditingController(text: widget.initialConfig.apiKey);
    _apiUrl = TextEditingController(text: widget.initialConfig.apiUrl);
    _model = TextEditingController(text: widget.initialConfig.model);
    _models = List<String>.from(widget.initialConfig.availableModels);
    _apiKey.addListener(_refreshApiKeyMask);
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _toastEntry?.remove();
    _apiKey.removeListener(_refreshApiKeyMask);
    _apiKey.dispose();
    _apiUrl.dispose();
    _model.dispose();
    super.dispose();
  }

  void _refreshApiKeyMask() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _pasteFromClipboard(TextEditingController controller) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (!mounted) {
      return;
    }
    if (text == null || text.isEmpty) {
      _showSnack('剪贴板没有可粘贴的文本');
      return;
    }
    controller.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: text.length));
  }

  Future<void> _fetchModels() async {
    setState(() => _loadingModels = true);
    try {
      final fetched = await widget.ai.fetchModels(_currentConfig());
      if (!mounted) {
        return;
      }
      setState(() => _models = fetched);
      _showSnack(fetched.isEmpty ? '未获取到可用模型' : '已获取 ${fetched.length} 个模型');
    } catch (error) {
      if (mounted) {
        _showSnack('$error');
      }
    } finally {
      if (mounted) {
        setState(() => _loadingModels = false);
      }
    }
  }

  Future<void> _testConnection() async {
    setState(() => _testingConnection = true);
    try {
      await widget.ai.testConnection(_currentConfig());
      if (mounted) {
        _showSnack('连接测试成功');
      }
    } catch (error) {
      if (mounted) {
        _showSnack('$error');
      }
    } finally {
      if (mounted) {
        setState(() => _testingConnection = false);
      }
    }
  }

  AiConfig _currentConfig() => AiConfig(
        apiKey: _apiKey.text.trim(),
        apiUrl: _apiUrl.text.trim().isEmpty
            ? AiConfig.defaults.apiUrl
            : _apiUrl.text.trim(),
        model: _model.text.trim().isEmpty
            ? AiConfig.defaults.model
            : _model.text.trim(),
        availableModels: _models,
      );

  void _showSnack(String message) {
    if (!mounted) {
      return;
    }
    _toastTimer?.cancel();
    _toastEntry?.remove();
    _toastEntry = null;

    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
      return;
    }

    _toastEntry = OverlayEntry(
      builder: (context) {
        final theme = Theme.of(context);
        return Positioned(
          left: 16,
          right: 16,
          bottom: 20,
          child: SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Material(
                color: theme.colorScheme.inverseSurface,
                elevation: 8,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Text(
                    message,
                    style: TextStyle(color: theme.colorScheme.onInverseSurface),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    overlay.insert(_toastEntry!);
    _toastTimer = Timer(const Duration(seconds: 3), () {
      _toastEntry?.remove();
      _toastEntry = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final busy = _loadingModels || _testingConnection;
    return AlertDialog(
      title: Text(widget.firstTime ? '欢迎使用 - 配置 AI' : 'AI 配置'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.firstTime) ...[
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('首次使用需要填写 API Key，保存后即可使用 AI 建议。'),
                ),
                const SizedBox(height: 12),
              ],
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('免费 API Key 获取',
                          style: Theme.of(context).textTheme.titleSmall),
                      const SizedBox(height: 6),
                      const SelectableText(_freeApiKeyUrl),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: busy ? null : _openFreeApiUrl,
                            icon: const Icon(Icons.open_in_new),
                            label: const Text('打开网址'),
                          ),
                          OutlinedButton.icon(
                            onPressed: busy ? null : _copyFreeApiUrl,
                            icon: const Icon(Icons.copy),
                            label: const Text('复制网址'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _buildApiKeyField(busy),
              const SizedBox(height: 12),
              TextField(
                controller: _apiUrl,
                decoration: InputDecoration(
                  labelText: 'API URL',
                  suffixIcon: IconButton(
                    tooltip: '粘贴',
                    onPressed: busy ? null : () => _pasteFromClipboard(_apiUrl),
                    icon: const Icon(Icons.content_paste),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _model,
                decoration: InputDecoration(
                  labelText: '模型',
                  suffixIcon: SizedBox(
                    width: _models.isEmpty ? 48 : 96,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '粘贴',
                          onPressed:
                              busy ? null : () => _pasteFromClipboard(_model),
                          icon: const Icon(Icons.content_paste),
                        ),
                        if (_models.isNotEmpty)
                          PopupMenuButton<String>(
                            tooltip: '选择模型',
                            icon: const Icon(Icons.arrow_drop_down),
                            onSelected:
                                busy ? null : (value) => _model.text = value,
                            itemBuilder: (context) => [
                              for (final item in _models)
                                PopupMenuItem(value: item, child: Text(item)),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: busy ? null : _fetchModels,
                    icon: _loadingModels
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cloud_download_outlined),
                    label: Text(_loadingModels ? '获取中...' : '获取模型'),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy ? null : _testConnection,
                    icon: _testingConnection
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.network_check),
                    label: Text(_testingConnection ? '测试中...' : '测试连接'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('取消')),
        FilledButton(onPressed: busy ? null : _save, child: const Text('保存')),
      ],
    );
  }

  Widget _buildApiKeyField(bool busy) {
    final mask = '*' * _apiKey.text.characters.length;
    final color = Theme.of(context).colorScheme.onSurface;
    final transparentText =
        _hideApiKey ? const TextStyle(color: Colors.transparent) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Stack(
          children: [
            TextField(
              controller: _apiKey,
              keyboardType: TextInputType.text,
              obscureText: false,
              autocorrect: false,
              enableSuggestions: true,
              enableInteractiveSelection: true,
              textCapitalization: TextCapitalization.none,
              style: transparentText,
              decoration: const InputDecoration(labelText: 'API Key'),
            ),
            if (_hideApiKey && mask.isNotEmpty)
              Positioned.fill(
                left: 12,
                right: 12,
                child: IgnorePointer(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        mask,
                        maxLines: 1,
                        overflow: TextOverflow.fade,
                        softWrap: false,
                        style: TextStyle(color: color),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton.filledTonal(
                tooltip: _hideApiKey ? '显示' : '隐藏',
                onPressed: busy
                    ? null
                    : () => setState(() => _hideApiKey = !_hideApiKey),
                icon: Icon(_hideApiKey
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined),
              ),
              IconButton.filledTonal(
                tooltip: '粘贴',
                onPressed: busy ? null : () => _pasteFromClipboard(_apiKey),
                icon: const Icon(Icons.content_paste),
              ),
              IconButton.filledTonal(
                tooltip: '清空',
                onPressed: busy || _apiKey.text.isEmpty ? null : _apiKey.clear,
                icon: const Icon(Icons.clear),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _openFreeApiUrl() async {
    final opened = await launchUrl(Uri.parse(_freeApiKeyUrl),
        mode: LaunchMode.externalApplication);
    if (mounted && !opened) {
      _showSnack('无法打开网址，请复制后在浏览器访问');
    }
  }

  Future<void> _copyFreeApiUrl() async {
    await Clipboard.setData(const ClipboardData(text: _freeApiKeyUrl));
    if (mounted) {
      _showSnack('网址已复制');
    }
  }

  void _save() {
    if (_apiKey.text.trim().isEmpty) {
      _showSnack('请先填写 API Key');
      return;
    }
    Navigator.pop(context, _currentConfig());
  }
}

/// AI 建议的一次结果：正文 + 格式校验遗留问题。
class _SuggestionPayload {
  const _SuggestionPayload({
    required this.text,
    this.issues = const [],
    this.notice = '',
  });

  final String text;

  /// 格式校验未通过的问题（为空表示完全合规）。
  final List<String> issues;

  /// 生成过程的说明，例如重试了几次、是否退回本地整理。
  final String notice;
}

class _AiSuggestionDialog extends StatefulWidget {
  const _AiSuggestionDialog({
    required this.initialPayload,
    required this.onRegenerate,
  });

  final _SuggestionPayload initialPayload;
  final Future<_SuggestionPayload> Function(String feedback) onRegenerate;

  @override
  State<_AiSuggestionDialog> createState() => _AiSuggestionDialogState();
}

class _AiSuggestionDialogState extends State<_AiSuggestionDialog> {
  late _SuggestionPayload _payload;
  final _feedbackController = TextEditingController();
  var _regenerating = false;

  // 常用重新生成建议：基于历史记录中反复出现的 AI 稳定性问题。
  static const _commonSuggestions = [
    '明日工作计划需要补充预计进度',
    '今日工作进度不要写“预计”',
    '100%完成的任务不要出现在明日计划',
    '删除末尾省略号',
    '明日计划写得更具体',
    '休息日明日计划只写“休息”',
  ];

  void _useSuggestion(String text) {
    _feedbackController.text = text;
    _feedbackController.selection =
        TextSelection.collapsed(offset: text.length);
  }

  @override
  void initState() {
    super.initState();
    _payload = widget.initialPayload;
  }

  @override
  void dispose() {
    _feedbackController.dispose();
    super.dispose();
  }

  Future<void> _regenerate() async {
    FocusScope.of(context).unfocus();
    setState(() => _regenerating = true);
    try {
      final next = await widget.onRegenerate(_feedbackController.text.trim());
      if (!mounted) {
        return;
      }
      setState(() => _payload = next);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('重新生成失败：$error')));
      }
    } finally {
      if (mounted) {
        setState(() => _regenerating = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final availableHeight = media.size.height - media.viewInsets.bottom - 180;
    final contentHeight = availableHeight.clamp(320.0, 600.0);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusScope.of(context).unfocus(),
      child: AlertDialog(
        title: const Text('AI 建议'),
        content: SizedBox(
          width: 640,
          height: contentHeight,
          child: SingleChildScrollView(
            keyboardDismissBehavior:
                ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // AI 文本区域设最小高度，防止在手机上被下方预设选项挤压到不可见。
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: contentHeight * 0.4,
                    maxHeight: contentHeight * 0.6,
                  ),
                  child: Scrollbar(
                    child: SingleChildScrollView(
                      child: SelectableText(_payload.text),
                    ),
                  ),
                ),
                if (_payload.notice.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.fact_check_outlined,
                          size: 16, color: Colors.grey[700]),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _payload.notice,
                          style: TextStyle(
                              fontSize: 12, color: Colors.grey[700]),
                        ),
                      ),
                    ],
                  ),
                ],
                if (_payload.issues.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xfffff4e5),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xffffd8a8)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.warning_amber_rounded,
                                size: 16, color: Color(0xffb45309)),
                            SizedBox(width: 6),
                            Text('格式检查未完全通过，应用前请手工确认',
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xffb45309))),
                          ],
                        ),
                        const SizedBox(height: 4),
                        for (final issue in _payload.issues.take(5))
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text('· $issue',
                                style: const TextStyle(
                                    fontSize: 12, color: Color(0xff7c2d12))),
                          ),
                      ],
                    ),
                  ),
                ],
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: Text('重新生成时可填写的调整要求（可选）',
                    style: Theme.of(context).textTheme.titleSmall),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _feedbackController,
                minLines: 1,
                maxLines: 3,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => FocusScope.of(context).unfocus(),
                decoration: const InputDecoration(
                  hintText: '不满意时再填，例如：明日计划更具体；不要使用“推进”这类词',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final suggestion in _commonSuggestions)
                      ActionChip(
                        label: Text(suggestion),
                        onPressed: () => _useSuggestion(suggestion),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ),
        actions: [
          TextButton(
              onPressed: _regenerating ? null : () => Navigator.pop(context),
              child: const Text('关闭')),
          OutlinedButton.icon(
            onPressed: _regenerating ? null : _regenerate,
            icon: _regenerating
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
            label: Text(_regenerating ? '生成中...' : '重新生成'),
          ),
          FilledButton(
            onPressed: _regenerating
                ? null
                : () => Navigator.pop(context, _payload.text),
            child: const Text('应用建议'),
          ),
        ],
      ),
    );
  }
}

class _HeaderFields extends StatelessWidget {
  const _HeaderFields({
    required this.userController,
    required this.deptController,
    required this.dateController,
    required this.onPickDate,
  });

  final TextEditingController userController;
  final TextEditingController deptController;
  final TextEditingController dateController;
  final VoidCallback onPickDate;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        SizedBox(
            width: 220,
            child: TextField(
                controller: userController,
                decoration: const InputDecoration(
                    labelText: '姓名', border: OutlineInputBorder()))),
        SizedBox(
            width: 220,
            child: TextField(
                controller: deptController,
                decoration: const InputDecoration(
                    labelText: '部门', border: OutlineInputBorder()))),
        SizedBox(
          width: 240,
          child: TextField(
            controller: dateController,
            readOnly: true,
            onTap: onPickDate,
            decoration: InputDecoration(
              labelText: '汇报日期',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: '选择日期',
                onPressed: onPickDate,
                icon: const Icon(Icons.calendar_today_outlined),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _InputFields extends StatefulWidget {
  const _InputFields({
    required this.template,
    required this.controllers,
    this.subGoals = const [],
    this.onPickSubGoal,
    this.onManageGoals,
  });

  final List<ReportTemplateItem> template;
  final Map<String, TextEditingController> controllers;

  /// 当月的未完成子目标，点击即带入今日工作。
  final List<MonthlySubGoal> subGoals;
  final ValueChanged<MonthlySubGoal>? onPickSubGoal;
  final VoidCallback? onManageGoals;

  @override
  State<_InputFields> createState() => _InputFieldsState();
}

class _InputFieldsState extends State<_InputFields> {
  var _templateMode = false;
  final _picked = <String>{};

  void _pick(MonthlySubGoal sub) {
    widget.onPickSubGoal?.call(sub);
    setState(() => _picked.add(sub.id));
  }

  Widget _subGoalSection(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('本月子目标', style: theme.textTheme.titleSmall),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '点击可带入今日工作',
                style: TextStyle(fontSize: 12, color: theme.hintColor),
              ),
            ),
            TextButton.icon(
              onPressed: widget.onManageGoals,
              icon: const Icon(Icons.flag_outlined, size: 18),
              label: const Text('管理'),
            ),
          ],
        ),
        if (widget.subGoals.isEmpty)
          Text(
            '还没有月度目标。先点“管理”定下本月目标，日报就能从子目标展开。',
            style: TextStyle(fontSize: 12, color: theme.hintColor),
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final sub in widget.subGoals)
                ActionChip(
                  avatar: Icon(
                    Icons.playlist_add,
                    size: 16,
                    color: _picked.contains(sub.id)
                        ? theme.colorScheme.primary
                        : null,
                  ),
                  label: Text(
                    sub.progress.trim().isEmpty
                        ? sub.title
                        : '${sub.title} · ${sub.progress}',
                  ),
                  onPressed: () => _pick(sub),
                ),
            ],
          ),
        const SizedBox(height: 12),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('工作内容填写区',
                style: Theme.of(context).textTheme.titleMedium),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('自由文本')),
                ButtonSegment(value: true, label: Text('模板填写')),
              ],
              selected: {_templateMode},
              onSelectionChanged: (value) =>
                  setState(() => _templateMode = value.first),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (widget.subGoals.isNotEmpty || widget.onManageGoals != null)
          _subGoalSection(context),
        for (final item in widget.template) ...[
          if (_templateMode)
            _TemplateFieldEditor(
              title: item.title,
              controller: widget.controllers[item.key]!,
            )
          else
            TextField(
              controller: widget.controllers[item.key],
              minLines: 5,
              maxLines: 8,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                  labelText: item.title,
                  alignLabelWithHint: true,
                  border: const OutlineInputBorder()),
            ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}

/// 模板填写编辑器：把一个大区拆成多行，每行固定 4 列
/// （任务名、进度、当前工作节点、预期工作）。空列序列化时跳过，
/// 不生成对应的括号内容，例如已完成的任务空掉“预期工作”会生成“任务名（进度，当前节点）”。
class _TemplateFieldEditor extends StatefulWidget {
  const _TemplateFieldEditor({required this.title, required this.controller});

  final String title;
  final TextEditingController controller;

  @override
  State<_TemplateFieldEditor> createState() => _TemplateFieldEditorState();
}

class _TemplateFieldEditorState extends State<_TemplateFieldEditor> {
  late List<_TaskRowControllers> _rows;

  @override
  void initState() {
    super.initState();
    _rows = _buildRows(widget.controller.text);
    // 点击月度子目标、应用 AI 建议等外部操作会直接改文本；
    // 不监听的话文本里有内容、界面上却没有对应行。
    widget.controller.addListener(_onTextChangedOutside);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChangedOutside);
    for (final row in _rows) {
      row.removeListener(_syncToController);
      row.dispose();
    }
    super.dispose();
  }

  List<_TaskRowControllers> _buildRows(String text) {
    final parsed = _parseTemplateRows(text);
    final rows = parsed.isEmpty
        ? [_TaskRowControllers.empty()]
        : parsed.map(_TaskRowControllers.fromRow).toList();
    for (final row in rows) {
      row.addListener(_syncToController);
    }
    return rows;
  }

  void _syncToController() {
    final serialized = _serializeTemplateRows(
        _rows.map((row) => row.toRow()).toList());
    if (serialized != widget.controller.text) {
      widget.controller.text = serialized;
    }
  }

  /// 文本被外部改动时重建行；自己写回文本（_syncToController）不算外部改动。
  void _onTextChangedOutside() {
    final text = widget.controller.text;
    final current = _serializeTemplateRows(
        _rows.map((row) => row.toRow()).toList());
    if (text == current) {
      return;
    }
    final old = _rows;
    setState(() => _rows = _buildRows(text));
    for (final row in old) {
      row.removeListener(_syncToController);
      row.dispose();
    }
  }

  void _addRow() {
    setState(() {
      final row = _TaskRowControllers.empty();
      row.addListener(_syncToController);
      _rows.add(row);
    });
  }

  void _removeRow(int index) {
    if (_rows.length <= 1) {
      // 只剩一行时清空内容，保留一个空行供继续填写。
      setState(() => _rows.first.clear());
      _syncToController();
      return;
    }
    setState(() {
      final removed = _rows.removeAt(index);
      removed.removeListener(_syncToController);
      removed.dispose();
    });
    _syncToController();
  }

  /// 构造一行 4 列 TextField + 删除按钮。
  /// [stacked]=true 时纵向堆叠（窄屏），=false 时横向 Row（宽屏，每列用 Expanded）。
  List<Widget> _rowChildren(int i, {required bool stacked}) {
    final gap = stacked ? 6.0 : 6.0;
    final fields = <Widget>[
      TextField(
        controller: _rows[i].name,
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => FocusScope.of(context).nextFocus(),
        decoration: const InputDecoration(
          labelText: '任务名',
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
      TextField(
        controller: _rows[i].progress,
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => FocusScope.of(context).nextFocus(),
        decoration: const InputDecoration(
          labelText: '进度',
          hintText: '65%/预计80%',
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
      TextField(
        controller: _rows[i].current,
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => FocusScope.of(context).nextFocus(),
        decoration: const InputDecoration(
          labelText: '当前工作节点',
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
      TextField(
        controller: _rows[i].planned,
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => FocusScope.of(context).nextFocus(),
        decoration: const InputDecoration(
          labelText: '预期工作',
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
    ];
    // 删除按钮：横排用紧凑 IconButton，纵排用对齐右下的 TextButton。
    final deleteBtn = stacked
        ? Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => _removeRow(i),
              icon: const Icon(Icons.remove_circle_outline, size: 18),
              label: const Text('删除该行'),
            ),
          )
        : IconButton(
            tooltip: '删除该行',
            icon: const Icon(Icons.remove_circle_outline),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            onPressed: () => _removeRow(i),
          );

    if (stacked) {
      final result = <Widget>[];
      for (var j = 0; j < fields.length; j++) {
        result.add(fields[j]);
        if (j < fields.length - 1) result.add(SizedBox(height: gap));
      }
      result.add(SizedBox(height: gap));
      result.add(deleteBtn);
      return result;
    }
    // 横排：用 flex 控制列宽 3:1:3:3
    final flexes = [3, 1, 3, 3];
    final result = <Widget>[];
    for (var j = 0; j < fields.length; j++) {
      result.add(Expanded(flex: flexes[j], child: fields[j]));
      if (j < fields.length - 1) result.add(SizedBox(width: gap));
    }
    result.add(const SizedBox(width: 4));
    result.add(deleteBtn);
    return result;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.title, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        for (var i = 0; i < _rows.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            // 窄屏（手机）一行 4 列 + 删除按钮会溢出，改用 LayoutBuilder 自适应：
            // 宽度足够时一行横排，不够时纵向堆叠每列。
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 4 个 TextField + 间距 + 删除按钮，窄屏横排会溢出。
                // 阈值 1100：手机竖屏（~1216）走横排但用紧凑布局；
                // 更窄（分屏/小屏）走纵向堆叠。
                final wide = constraints.maxWidth >= 1100;
                if (wide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: _rowChildren(i, stacked: false),
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _rowChildren(i, stacked: true),
                );
              },
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _addRow,
            icon: const Icon(Icons.add),
            label: const Text('新建行'),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '空列不会生成对应内容。例如已完成的任务可空掉“预期工作”，生成“任务名（进度，当前节点）”。Tab 键可在列间快速切换。',
          style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
        ),
      ],
    );
  }
}

/// 企微发送群设置对话框。用独立 StatefulWidget 管理 controller 生命周期，
/// 避免 controller 在 dialog 关闭后被外部 dispose 导致 rebuild 报错。
class _WechatTargetDialog extends StatefulWidget {
  const _WechatTargetDialog({required this.initial});

  final String initial;

  @override
  State<_WechatTargetDialog> createState() => _WechatTargetDialogState();
}

class _WechatTargetDialogState extends State<_WechatTargetDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('企微发送设置'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('点击“发送到企微”时，自动打开企业微信并搜索以下群名：'),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              decoration: const InputDecoration(
                labelText: '群名',
                hintText: '默认：文件传输助手',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
                '留空使用“文件传输助手”。搜索进入群后，汇报内容已复制到剪贴板，直接 Ctrl+V 粘贴即可。',
                style: TextStyle(fontSize: 12)),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消')),
        FilledButton(
          onPressed: () {
            final value = _controller.text.trim();
            Navigator.pop(context, value.isEmpty ? '文件传输助手' : value);
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _TaskRow {
  const _TaskRow({
    this.name = '',
    this.progress = '',
    this.current = '',
    this.planned = '',
  });

  final String name;
  final String progress;
  final String current;
  final String planned;
}

class _TaskRowControllers {
  _TaskRowControllers._(
      this.name, this.progress, this.current, this.planned);

  factory _TaskRowControllers.empty() => _TaskRowControllers._(
        TextEditingController(),
        TextEditingController(),
        TextEditingController(),
        TextEditingController(),
      );

  factory _TaskRowControllers.fromRow(_TaskRow row) => _TaskRowControllers._(
        TextEditingController(text: row.name),
        TextEditingController(text: row.progress),
        TextEditingController(text: row.current),
        TextEditingController(text: row.planned),
      );

  final TextEditingController name;
  final TextEditingController progress;
  final TextEditingController current;
  final TextEditingController planned;

  void addListener(VoidCallback callback) {
    name.addListener(callback);
    progress.addListener(callback);
    current.addListener(callback);
    planned.addListener(callback);
  }

  void removeListener(VoidCallback callback) {
    name.removeListener(callback);
    progress.removeListener(callback);
    current.removeListener(callback);
    planned.removeListener(callback);
  }

  void clear() {
    name.clear();
    progress.clear();
    current.clear();
    planned.clear();
  }

  void dispose() {
    name.dispose();
    progress.dispose();
    current.dispose();
    planned.dispose();
  }

  _TaskRow toRow() => _TaskRow(
        name: name.text,
        progress: progress.text,
        current: current.text,
        planned: planned.text,
      );
}

/// 解析多行文本为模板行。每行格式“任务名（进度，当前节点，预期工作）”或纯任务名。
List<_TaskRow> _parseTemplateRows(String text) {
  final rows = <_TaskRow>[];
  for (final rawLine in text.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }
    final withoutBullet = line
        .replaceFirst(RegExp(r'^[a-zA-Z]{1,2}\.\s*'), '')
        .replaceFirst(RegExp(r'^\d+[、.]\s*'), '');
    final match =
        RegExp(r'^(.*?)\s*[（(]([^）)]*)[）)]\s*$').firstMatch(withoutBullet);
    if (match != null) {
      final name = match.group(1)!.trim();
      final parts = match
          .group(2)!
          .split(RegExp(r'[,，]'))
          .map((part) => part.trim())
          .where((part) => part.isNotEmpty)
          .toList();
      // 只有百分比才算“进度”；第一段不是百分比时（例如“待补充今日进展”）
      // 归到“当前工作节点”，否则会跑到进度框里，来回序列化还会改坏原文。
      final hasProgress =
          parts.isNotEmpty && RegExp(r'^预计?\s*\d{1,3}\s*%$').hasMatch(parts[0]);
      final rest = parts.sublist(hasProgress ? 1 : 0);
      rows.add(_TaskRow(
        name: name,
        progress: hasProgress ? parts[0] : '',
        current: rest.isNotEmpty ? rest[0] : '',
        planned: rest.length > 1 ? rest.sublist(1).join('，') : '',
      ));
    } else {
      rows.add(_TaskRow(name: withoutBullet));
    }
  }
  return rows;
}

/// 把模板行序列化为多行文本。空列跳过；任务名为空的整行跳过。
String _serializeTemplateRows(List<_TaskRow> rows) {
  final lines = <String>[];
  for (final row in rows) {
    final name = row.name.trim();
    if (name.isEmpty) {
      continue;
    }
    final parts = <String>[
      if (row.progress.trim().isNotEmpty) row.progress.trim(),
      if (row.current.trim().isNotEmpty) row.current.trim(),
      if (row.planned.trim().isNotEmpty) row.planned.trim(),
    ];
    if (parts.isEmpty) {
      lines.add(name);
    } else {
      lines.add('$name（${parts.join('，')}）');
    }
  }
  return lines.join('\n');
}

class _OutputField extends StatelessWidget {
  const _OutputField({required this.controller});

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('生成的汇报内容', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        TextField(
            controller: controller,
            readOnly: true,
            minLines: 14,
            maxLines: 20,
            decoration: const InputDecoration(border: OutlineInputBorder())),
      ],
    );
  }
}
