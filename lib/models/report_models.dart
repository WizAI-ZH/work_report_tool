class ReportTemplateItem {
  const ReportTemplateItem({required this.title, required this.key});

  final String title;
  final String key;

  factory ReportTemplateItem.fromJson(Map<String, dynamic> json) {
    return ReportTemplateItem(
      title: json['title'] as String? ?? '',
      key: json['key'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {'title': title, 'key': key};
}

class ReportRecord {
  const ReportRecord({
    required this.user,
    required this.department,
    required this.date,
    required this.fields,
    required this.report,
  });

  final String user;
  final String department;
  final String date;
  final Map<String, String> fields;
  final String report;

  factory ReportRecord.fromJson(Map<String, dynamic> json) {
    final fields = <String, String>{};
    for (final entry in json.entries) {
      if (!{'user', 'dept', 'department', 'date', 'report', 'fields'}.contains(entry.key)) {
        fields[entry.key] = entry.value?.toString() ?? '';
      }
    }
    final rawFields = json['fields'];
    if (rawFields is Map) {
      fields.addAll(rawFields.map((key, value) => MapEntry('$key', '$value')));
    }

    return ReportRecord(
      user: json['user'] as String? ?? '',
      department: (json['department'] ?? json['dept']) as String? ?? '',
      date: json['date'] as String? ?? '',
      fields: fields,
      report: json['report'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'user': user,
        'department': department,
        'date': date,
        'fields': fields,
        'report': report,
      };
}

class AiConfig {
  const AiConfig({
    required this.apiKey,
    required this.apiUrl,
    required this.model,
    required this.availableModels,
  });

  final String apiKey;
  final String apiUrl;
  final String model;
  final List<String> availableModels;

  static const defaults = AiConfig(
    apiKey: '',
    apiUrl: 'https://api.chatanywhere.tech/v1/chat/completions',
    model: 'deepseek-v3.2',
    availableModels: ['deepseek-v3.2', 'deepseek-chat', 'gpt-3.5-turbo', 'gpt-4o', 'gpt-4o-mini'],
  );

  factory AiConfig.fromJson(Map<String, dynamic> json) {
    final rawModels = json['available_models'];
    return AiConfig(
      apiKey: json['api_key'] as String? ?? defaults.apiKey,
      apiUrl: json['api_url'] as String? ?? defaults.apiUrl,
      model: json['model'] as String? ?? defaults.model,
      availableModels: rawModels is List
          ? rawModels.map((value) => '$value').toList()
          : defaults.availableModels,
    );
  }

  Map<String, dynamic> toJson() => {
        'api_key': apiKey,
        'api_url': apiUrl,
        'model': model,
        'available_models': availableModels,
      };
}

class TaskItem {
  const TaskItem({
    required this.id,
    required this.name,
    required this.progress,
    required this.completed,
    required this.planned,
    required this.createdAt,
    required this.status,
  });

  final String id;
  final String name;
  final String progress;
  final String completed;
  final String planned;
  final String createdAt;
  final String status;

  factory TaskItem.fromJson(Map<String, dynamic> json) {
    return TaskItem(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      progress: json['progress'] as String? ?? '0%',
      completed: json['completed'] as String? ?? '',
      planned: json['planned'] as String? ?? '',
      createdAt: json['created_at'] as String? ?? '',
      status: json['status'] as String? ?? 'in_progress',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'progress': progress,
        'completed': completed,
        'planned': planned,
        'created_at': createdAt,
        'status': status,
      };
}

/// 月度目标下的子目标（关键结果）。
/// 日报填写时可勾选子目标一键带入任务行，让日报与月度目标对齐。
class MonthlySubGoal {
  const MonthlySubGoal({
    required this.id,
    required this.title,
    this.progress = '',
    this.status = 'active',
    this.note = '',
  });

  final String id;
  final String title;

  /// 当前进度，纯百分比文本，例如 "65%"；空表示未填写。
  final String progress;

  /// active | done
  final String status;
  final String note;

  bool get isDone => status == 'done';

  MonthlySubGoal copyWith({
    String? title,
    String? progress,
    String? status,
    String? note,
  }) {
    return MonthlySubGoal(
      id: id,
      title: title ?? this.title,
      progress: progress ?? this.progress,
      status: status ?? this.status,
      note: note ?? this.note,
    );
  }

  factory MonthlySubGoal.fromJson(Map<String, dynamic> json) {
    return MonthlySubGoal(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      progress: json['progress'] as String? ?? '',
      status: json['status'] as String? ?? 'active',
      note: json['note'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'progress': progress,
        'status': status,
        'note': note,
      };
}

/// 月度目标：一个月可以有多条目标，每条目标下挂若干子目标。
class MonthlyGoal {
  const MonthlyGoal({
    required this.id,
    required this.month,
    required this.title,
    required this.subGoals,
    required this.createdAt,
  });

  final String id;

  /// 所属月份，格式 yyyy-MM。
  final String month;
  final String title;
  final List<MonthlySubGoal> subGoals;
  final String createdAt;

  int get subGoalCount => subGoals.length;

  int get doneCount => subGoals.where((goal) => goal.isDone).length;

  /// 子目标完成率，0~1；无子目标时为 0。
  double get completionRate =>
      subGoals.isEmpty ? 0 : doneCount / subGoals.length;

  MonthlyGoal copyWith({
    String? title,
    List<MonthlySubGoal>? subGoals,
  }) {
    return MonthlyGoal(
      id: id,
      month: month,
      title: title ?? this.title,
      subGoals: subGoals ?? this.subGoals,
      createdAt: createdAt,
    );
  }

  factory MonthlyGoal.fromJson(Map<String, dynamic> json) {
    final rawSubGoals = json['sub_goals'];
    return MonthlyGoal(
      id: json['id'] as String? ?? '',
      month: json['month'] as String? ?? '',
      title: json['title'] as String? ?? '',
      subGoals: rawSubGoals is List
          ? rawSubGoals
              .whereType<Map>()
              .map((item) =>
                  MonthlySubGoal.fromJson(item.cast<String, dynamic>()))
              .where((item) => item.title.trim().isNotEmpty)
              .toList()
          : const [],
      createdAt: json['created_at'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'month': month,
        'title': title,
        'sub_goals': subGoals.map((item) => item.toJson()).toList(),
        'created_at': createdAt,
      };
}

/// AI 生成的任务条目（结构化契约的最小单元）。
class AiTaskItem {
  const AiTaskItem({
    required this.name,
    this.progress = '',
    this.completed = '',
    this.planned = '',
  });

  final String name;

  /// 今日为纯百分比 "65%"；明日为 "预计80%"；日常持续类可为空。
  final String progress;

  /// 今日完成情况或明日预计完成内容。
  final String completed;
  final String planned;

  factory AiTaskItem.fromJson(Map<String, dynamic> json) {
    return AiTaskItem(
      name: (json['name'] ?? '').toString(),
      progress: (json['progress'] ?? '').toString(),
      completed: (json['completed'] ?? '').toString(),
      planned: (json['planned'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'progress': progress,
        'completed': completed,
        'planned': planned,
      };

  /// 序列化为一行汇报文本：任务名（进度，完成情况，后续计划）
  String toLine() {
    final parts = <String>[
      if (progress.trim().isNotEmpty) progress.trim(),
      if (completed.trim().isNotEmpty) completed.trim(),
      if (planned.trim().isNotEmpty) planned.trim(),
    ];
    if (parts.isEmpty) {
      return name.trim();
    }
    return '${name.trim()}（${parts.join('，')}）';
  }
}

/// AI 一次生成的完整结构化结果。
class AiGeneratedReport {
  const AiGeneratedReport({
    required this.todayTasks,
    required this.tomorrowTasks,
    this.tomorrowIsRest = false,
  });

  final List<AiTaskItem> todayTasks;
  final List<AiTaskItem> tomorrowTasks;

  /// 明日休息：明日计划只输出“休息”，不编号。
  final bool tomorrowIsRest;

  /// 今日工作文本（每行一条，不含编号）。
  String todayText() => todayTasks.map((task) => task.toLine()).join('\n');

  /// 明日计划文本。休息日返回“休息”。
  String tomorrowText() {
    if (tomorrowIsRest) {
      return '休息';
    }
    return tomorrowTasks.map((task) => task.toLine()).join('\n');
  }

  AiGeneratedReport copyWith({
    List<AiTaskItem>? todayTasks,
    List<AiTaskItem>? tomorrowTasks,
    bool? tomorrowIsRest,
  }) {
    return AiGeneratedReport(
      todayTasks: todayTasks ?? this.todayTasks,
      tomorrowTasks: tomorrowTasks ?? this.tomorrowTasks,
      tomorrowIsRest: tomorrowIsRest ?? this.tomorrowIsRest,
    );
  }

  Map<String, dynamic> toJson() => {
        'today': todayTasks.map((item) => item.toJson()).toList(),
        'tomorrow': tomorrowTasks.map((item) => item.toJson()).toList(),
        'tomorrow_is_rest': tomorrowIsRest,
      };
}

/// 发送与归档配置。
class SendConfig {
  const SendConfig({
    this.archiveEnabled = true,
    this.archiveDir = '',
    this.keyboardAutoSend = false,
    this.autoSendAfterArchive = false,
    this.reminderEnabled = false,
    this.reminderTime = '18:00',
  });

  /// 生成汇报后自动归档为本地文件。
  final bool archiveEnabled;

  /// 归档目录，空表示使用默认目录（文档/工作汇报归档）。
  final String archiveDir;

  /// Windows 端用键盘注入自动完成「粘贴 + 发送」最后一步。
  final bool keyboardAutoSend;

  /// 归档成功后立即走发送流程。
  final bool autoSendAfterArchive;

  /// 工作日定时提醒填写汇报。
  final bool reminderEnabled;

  /// 提醒时间，格式 HH:mm。
  final String reminderTime;

  factory SendConfig.fromJson(Map<String, dynamic> json) {
    return SendConfig(
      archiveEnabled: json['archive_enabled'] as bool? ?? true,
      archiveDir: json['archive_dir'] as String? ?? '',
      keyboardAutoSend: json['keyboard_auto_send'] as bool? ?? false,
      autoSendAfterArchive: json['auto_send_after_archive'] as bool? ?? false,
      reminderEnabled: json['reminder_enabled'] as bool? ?? false,
      reminderTime: json['reminder_time'] as String? ?? '18:00',
    );
  }

  Map<String, dynamic> toJson() => {
        'archive_enabled': archiveEnabled,
        'archive_dir': archiveDir,
        'keyboard_auto_send': keyboardAutoSend,
        'auto_send_after_archive': autoSendAfterArchive,
        'reminder_enabled': reminderEnabled,
        'reminder_time': reminderTime,
      };

  SendConfig copyWith({
    bool? archiveEnabled,
    String? archiveDir,
    bool? keyboardAutoSend,
    bool? autoSendAfterArchive,
    bool? reminderEnabled,
    String? reminderTime,
  }) {
    return SendConfig(
      archiveEnabled: archiveEnabled ?? this.archiveEnabled,
      archiveDir: archiveDir ?? this.archiveDir,
      keyboardAutoSend: keyboardAutoSend ?? this.keyboardAutoSend,
      autoSendAfterArchive: autoSendAfterArchive ?? this.autoSendAfterArchive,
      reminderEnabled: reminderEnabled ?? this.reminderEnabled,
      reminderTime: reminderTime ?? this.reminderTime,
    );
  }
}
