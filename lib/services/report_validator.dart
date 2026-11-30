import '../models/report_models.dart';

/// 一条校验问题。[message] 会原样回灌给 AI 作为重生成指令，
/// 因此必须写成可执行的修正要求。
class ReportValidationIssue {
  const ReportValidationIssue(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

class ReportValidationResult {
  const ReportValidationResult(this.issues);

  final List<ReportValidationIssue> issues;

  bool get isValid => issues.isEmpty;

  String get feedback => issues.map((issue) => '- ${issue.message}').join('\n');
}

/// 汇报格式校验器：把"AI 生成的东西符合默认格式"这件事变成可执行的规则，
/// 而不是只靠 prompt 约束。规则与 ai_service 的格式说明一一对应。
class ReportValidator {
  /// 今日进度：纯百分比，禁止"预计"。
  static final todayProgressPattern = RegExp(r'^(100|\d{1,2})%$');

  /// 明日进度：预计百分比，或留空（日常持续性工作）。
  static final tomorrowProgressPattern = RegExp(r'^预计(100|\d{1,2})%$');

  static final _ellipsisTail = RegExp(r'(…+|\.{3,})\s*$');
  static final _markdownNoise = RegExp(r'(\*\*|__|^\s*#+\s|^\s*[-*]\s)');

  /// 解释性废话，例如“用户原始输入未提供今日完成情况”。
  /// 这类句子不是工作内容，出现在汇报里既啰嗦又暴露了生成过程。
  static final _metaExplanation = RegExp(
    r'(用户(原始)?(输入|原文|提供)|未提供|未提及|无法判断|根据(以上|输入|内容)|推测)',
  );

  static const _placeholders = {
    '无',
    '暂无',
    '未提及',
    '无内容',
    '无数据',
    '待补充',
    '待填写',
    'n/a',
    'na',
    'none',
    'null',
  };

  static const maxTasksPerSection = 15;

  /// 解析百分比数字，失败返回 null。
  static int? parsePercent(String text) {
    final match = RegExp(r'(\d{1,3})\s*%').firstMatch(text.replaceAll('预计', ''));
    if (match == null) {
      return null;
    }
    final value = int.tryParse(match.group(1)!);
    if (value == null || value < 0 || value > 100) {
      return null;
    }
    return value;
  }

  /// 任务名归一化，用于比较"同名任务"。
  static String normalizeName(String name) {
    return name
        .replaceAll(RegExp(r'^[a-zA-Z]{1,2}\.\s*'), '')
        .replaceAll(RegExp(r'^\d+[、.]\s*'), '')
        .replaceAll(RegExp(r'[\s，,。.、：:；;（）()]'), '')
        .trim()
        .toLowerCase();
  }

  static bool _isPlaceholder(String value) {
    final normalized = value
        .trim()
        .replaceAll(RegExp(r'^[（(]+|[）)]+$'), '')
        .replaceAll(RegExp(r'[。.；;，,\s]'), '')
        .toLowerCase();
    return normalized.isEmpty || _placeholders.contains(normalized);
  }

  /// 公开给本地兜底逻辑复用：判断任务名是不是“无/暂无”这类占位内容。
  static bool isPlaceholder(String value) => _isPlaceholder(value);

  /// 校验 AI 结构化输出是否满足默认汇报格式。
  ReportValidationResult validate(
    AiGeneratedReport report, {
    required bool tomorrowMayBeRestDay,
    bool todaySourceEmpty = false,
    bool tomorrowSourceEmpty = false,
  }) {
    final issues = <ReportValidationIssue>[];

    if (todaySourceEmpty && report.todayTasks.isEmpty) {
      // 用户今日没有任何输入、AI 也没产出，不算错误，交给上层提示。
    } else if (report.todayTasks.isEmpty) {
      issues.add(const ReportValidationIssue(
        'today_empty',
        '今日工作完成情况必须至少包含一条任务，不能留空。',
      ));
    }

    if (report.todayTasks.length > maxTasksPerSection) {
      issues.add(ReportValidationIssue(
        'today_too_many',
        '今日工作完成情况共 ${report.todayTasks.length} 条，超过上限 $maxTasksPerSection 条，'
            '请合并同类项。',
      ));
    }
    if (report.tomorrowTasks.length > maxTasksPerSection) {
      issues.add(const ReportValidationIssue(
        'tomorrow_too_many',
        '明日工作计划条目过多，请合并同类项，控制在 $maxTasksPerSection 条以内。',
      ));
    }

    final todaySeen = <String>{};
    for (var i = 0; i < report.todayTasks.length; i++) {
      final task = report.todayTasks[i];
      final label = '今日第 ${i + 1} 条';
      final dedupeKey = normalizeName(task.name);
      if (dedupeKey.isNotEmpty && !todaySeen.add(dedupeKey)) {
        issues.add(ReportValidationIssue(
          'today_duplicate',
          '$label 与前面的任务重复，请合并成一条后再输出。',
        ));
      }

      if (task.name.trim().isEmpty) {
        issues.add(ReportValidationIssue(
          'today_name_empty',
          '$label 缺少任务名，每条必须写成“任务名（进度，完成情况）”。',
        ));
      } else if (_isPlaceholder(task.name)) {
        issues.add(ReportValidationIssue(
          'today_placeholder',
          '$label 的任务名“${task.name}”是占位内容，必须换成真实任务名；'
              '如果确实没有内容，请不要再输出这一条。',
        ));
      }

      if (!todayProgressPattern.hasMatch(task.progress.trim())) {
        issues.add(ReportValidationIssue(
          'today_progress_format',
          '$label 的进度“${task.progress}”格式不合法。今日进度只能是纯百分比，'
              '例如 65%、100%，禁止出现“预计”“约”“左右”。',
        ));
      }

      if (task.completed.trim().isEmpty) {
        issues.add(ReportValidationIssue(
          'today_completed_empty',
          '$label 缺少今日完成情况，括号内必须是“进度，完成情况”。',
        ));
      }

      _checkTextHygiene(issues, label, [task.name, task.completed, task.planned]);
    }

    if (tomorrowMayBeRestDay && report.tomorrowIsRest) {
      if (report.tomorrowTasks.isNotEmpty) {
        issues.add(const ReportValidationIssue(
          'rest_with_tasks',
          '已确认明日休息时，明日工作计划只能输出“休息”，不能再包含任何任务条目。',
        ));
      }
      return ReportValidationResult(issues);
    }

    if (report.tomorrowIsRest) {
      return ReportValidationResult(issues);
    }

    if (report.tomorrowTasks.isEmpty && !tomorrowSourceEmpty) {
      issues.add(const ReportValidationIssue(
        'tomorrow_empty',
        '用户已经填写了明日计划内容，明日工作计划不能为空。',
      ));
    }

    final todayProgressByName = <String, int>{};
    final todayCompletedByName = <String, bool>{};
    for (final task in report.todayTasks) {
      final key = normalizeName(task.name);
      if (key.isEmpty) {
        continue;
      }
      final percent = parsePercent(task.progress);
      if (percent != null) {
        todayProgressByName[key] = percent;
      }
      final percentIsFull = todayProgressPattern.hasMatch(task.progress.trim()) &&
          parsePercent(task.progress) == 100;
      todayCompletedByName[key] = percentIsFull && task.planned.trim().isEmpty;
    }

    final tomorrowSeen = <String>{};
    for (var i = 0; i < report.tomorrowTasks.length; i++) {
      final task = report.tomorrowTasks[i];
      final label = '明日第 ${i + 1} 条';
      final dedupeKey = normalizeName(task.name);
      if (dedupeKey.isNotEmpty && !tomorrowSeen.add(dedupeKey)) {
        issues.add(ReportValidationIssue(
          'tomorrow_duplicate',
          '$label 与前面的任务重复，请合并成一条后再输出。',
        ));
      }

      if (task.name.trim().isEmpty) {
        issues.add(ReportValidationIssue(
          'tomorrow_name_empty',
          '$label 缺少任务名。',
        ));
        continue;
      }
      if (_isPlaceholder(task.name)) {
        issues.add(ReportValidationIssue(
          'tomorrow_placeholder',
          '$label 的任务名“${task.name}”是占位内容，必须换成真实任务名。',
        ));
      }

      final progress = task.progress.trim();
      if (progress.isNotEmpty && !tomorrowProgressPattern.hasMatch(progress)) {
        issues.add(ReportValidationIssue(
          'tomorrow_progress_format',
          '$label 的预计进度“$progress”格式不合法。项目性工作必须写成“预计80%”这种形式；'
              '日常持续性工作可以留空进度，只写预计完成内容。',
        ));
      }

      if (task.completed.trim().isEmpty) {
        issues.add(ReportValidationIssue(
          'tomorrow_content_empty',
          '$label 缺少预计完成内容，括号内必须有内容。',
        ));
      }

      final key = normalizeName(task.name);
      final todayPercent = todayProgressByName[key];
      final tomorrowPercent = parsePercent(progress);
      if (todayPercent != null &&
          tomorrowPercent != null &&
          tomorrowPercent < todayPercent) {
        issues.add(ReportValidationIssue(
          'progress_backwards',
          '$label 的预计进度 $tomorrowPercent% 低于今日进度 $todayPercent%，'
              '明日进度不能倒退，必须大于等于今日进度。',
        ));
      }
      if (todayCompletedByName[key] == true) {
        issues.add(ReportValidationIssue(
          'completed_in_tomorrow',
          '$label 的事项在今日已经 100% 完成且没有后续内容，不应再出现在明日计划中。',
        ));
      }

      _checkTextHygiene(
          issues, label, [task.name, task.completed, task.planned]);
    }

    return ReportValidationResult(issues);
  }

  void _checkTextHygiene(
    List<ReportValidationIssue> issues,
    String label,
    List<String> texts,
  ) {
    for (final text in texts) {
      if (text.trim().isEmpty) {
        continue;
      }
      if (_ellipsisTail.hasMatch(text)) {
        issues.add(ReportValidationIssue(
          'ellipsis_tail',
          '$label 的内容“$text”以省略号结尾，条目必须写完整，禁止用“……”或“...”收尾。',
        ));
        break;
      }
    }
    for (final text in texts) {
      if (_markdownNoise.hasMatch(text)) {
        issues.add(ReportValidationIssue(
          'markdown_noise',
          '$label 出现 Markdown 标记（如 **、#、- ），汇报正文必须是纯文本。',
        ));
        break;
      }
    }
    for (final text in texts) {
      if (_metaExplanation.hasMatch(text)) {
        issues.add(ReportValidationIssue(
          'meta_explanation',
          '$label 写了“$text”这类解释性文字，属于废话。请直接写实际完成的工作；'
              '没有可写的内容就不要输出这一条。',
        ));
        break;
      }
    }
  }
}
