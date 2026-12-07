import '../models/report_models.dart';
import 'ai_report_parser.dart';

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

  /// 明日预计进度相对今日最多推进的百分点数，以及明日进度上限。
  /// 避免出现“今天 90%，明天就 100%”这种不切实际的跳跃。
  static const maxDailyProgressStep = 15;
  static const maxTomorrowPercent = 95;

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

  /// 只保留中日韩字符、字母和数字，用于判断两段描述是不是同一句话。
  static String _normalizeDetail(String value) {
    return value.replaceAll(RegExp(r'[^\u4e00-\u9fa5a-zA-Z0-9]'), '').toLowerCase();
  }

  /// 判断「完成情况」与「后续内容」是否重复。
  /// AI 常见毛病是把同一句话同时塞进这两个字段，渲染成“（0%，X。，X。）”。
  static bool isDuplicateDetail(String left, String right) {
    final a = _normalizeDetail(left);
    final b = _normalizeDetail(right);
    if (a.isEmpty || b.isEmpty) {
      return false;
    }
    if (a == b) {
      return true;
    }
    final shorter = a.length <= b.length ? a : b;
    final longer = a.length <= b.length ? b : a;
    if (shorter.length < 6) {
      return false;
    }
    // 一方几乎完整包含另一方（覆盖八成以上）也视为重复。
    return longer.contains(shorter) && shorter.length * 10 >= longer.length * 8;
  }

  /// 去掉同一字段里连续重复的分句，例如“X。，X。”。
  static String _collapseRepeatedSegments(String text) {
    final segments = text.split('，');
    final kept = <String>[];
    final seen = <String>{};
    for (final segment in segments) {
      final key = _normalizeDetail(segment);
      if (key.isEmpty) {
        continue;
      }
      if (!seen.add(key)) {
        continue;
      }
      kept.add(segment.trim());
    }
    return kept.join('，');
  }

  /// 兜底清洗：即使 AI 反复写出重复内容，也不会原样呈现给用户。
  /// 1) 去掉同一字段里重复的分句；2) completed 与 planned 重复时丢掉 planned；
  /// 3) 去掉只是把任务名复述一遍的分句（“横琴省赛收尾，横琴省赛收尾”）。
  static AiGeneratedReport sanitize(AiGeneratedReport report) {
    // 明日预计进度不能比今日推进太快，这里按今日同任务的进度做兜底收敛。
    final todayPercent = <String, int?>{
      for (final task in report.todayTasks)
        normalizeName(task.name): parsePercent(task.progress),
    };
    String clampTomorrowProgress(AiTaskItem task) {
      final today = todayPercent[normalizeName(task.name)];
      final percent = parsePercent(task.progress);
      if (today == null || percent == null) {
        return task.progress;
      }
      final cap = (today + maxDailyProgressStep).clamp(0, maxTomorrowPercent);
      if (percent <= cap) {
        return task.progress;
      }
      return '预计$cap%';
    }

    List<AiTaskItem> clean(List<AiTaskItem> tasks, {bool tomorrow = false}) {
      return [
        for (final task in tasks)
          () {
            final nameKey = _normalizeDetail(task.name);
            String dropNameEcho(String value) {
              if (value.trim().isEmpty) {
                return value;
              }
              final kept = value
                  .split('，')
                  .map((part) => part.trim())
                  .where((part) => part.isNotEmpty)
                  .where((part) => _normalizeDetail(part) != nameKey)
                  .toList();
              return kept.join('，');
            }

            final completed =
                dropNameEcho(_collapseRepeatedSegments(task.completed));
            var planned = dropNameEcho(_collapseRepeatedSegments(task.planned));
            if (isDuplicateDetail(completed, planned)) {
              planned = '';
            }
            final progress =
                tomorrow ? clampTomorrowProgress(task) : task.progress;
            if (completed == task.completed &&
                planned == task.planned &&
                progress == task.progress) {
              return task;
            }
            return AiTaskItem(
              name: task.name,
              progress: progress,
              completed: completed,
              planned: planned,
            );
          }(),
      ];
    }

    return AiGeneratedReport(
      todayTasks: clean(report.todayTasks),
      tomorrowTasks: clean(report.tomorrowTasks, tomorrow: true),
      tomorrowIsRest: report.tomorrowIsRest,
    );
  }

  /// 从用户今日原文里建立「任务名 → 是否写了百分比」索引，
  /// 用来判断 AI 有没有凭空补进度，或者把用户写的进度吃掉。
  static List<({String name, int? percent})> _sourceProgressIndex(String source) {
    if (source.trim().isEmpty) {
      return const [];
    }
    return [
      for (final task in AiReportParser().parseTaskLines(source, isTomorrow: false))
        if (!_isPlaceholder(task.name))
          (name: normalizeName(task.name), percent: parsePercent(task.progress)),
    ];
  }

  /// 在原文索引里找对应任务；找不到返回 null（不做任何进度判断，避免误杀）。
  static ({bool found, int? percent})? _lookupSource(
    String name,
    List<({String name, int? percent})> index,
  ) {
    final key = normalizeName(name);
    if (key.isEmpty) {
      return null;
    }
    for (final entry in index) {
      if (entry.name == key) {
        return (found: true, percent: entry.percent);
      }
    }
    for (final entry in index) {
      if (entry.name.isEmpty) {
        continue;
      }
      if (entry.name.contains(key) || key.contains(entry.name)) {
        return (found: true, percent: entry.percent);
      }
    }
    return null;
  }

  /// 校验 AI 结构化输出是否满足默认汇报格式。
  /// [todaySource] 为用户今日原文，用于判断进度是不是 AI 自行补的。
  ReportValidationResult validate(
    AiGeneratedReport report, {
    required bool tomorrowMayBeRestDay,
    bool todaySourceEmpty = false,
    bool tomorrowSourceEmpty = false,
    String todaySource = '',
  }) {
    final issues = <ReportValidationIssue>[];
    final sourceIndex = _sourceProgressIndex(todaySource);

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
    final unfinished = <({String name, String reason})>[];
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

      final progress = task.progress.trim();
      if (progress.isEmpty) {
        // 恒常性、日常持续性工作可以不写进度；但如果用户原文写了百分比，不能丢。
        final source = _lookupSource(task.name, sourceIndex);
        if (source != null && source.percent != null) {
          issues.add(ReportValidationIssue(
            'today_progress_missing',
            '$label 在用户原文里写了 ${source.percent}% 的进度，不能省略，'
                'progress 必须填 "${source.percent}%"。',
          ));
        }
      } else if (!todayProgressPattern.hasMatch(progress)) {
        issues.add(ReportValidationIssue(
          'today_progress_format',
          '$label 的进度“${task.progress}”格式不合法。今日进度只能留空或写纯百分比，'
              '例如 65%、100%，禁止出现“预计”“约”“左右”。',
        ));
      } else {
        // 用户原文没有写百分比的事项（恒常性/日常持续类工作），不允许 AI 自己补。
        final source = _lookupSource(task.name, sourceIndex);
        if (source != null && source.percent == null) {
          issues.add(ReportValidationIssue(
            'today_progress_invented',
            '$label 在用户原文里没有写进度，不得自行补成“$progress”。'
                '恒常性、日常持续性工作请把 progress 留空字符串，'
                '写成“任务名（完成情况）”即可，严禁补 0% 或其他数字。',
          ));
        }
      }

      if (task.completed.trim().isEmpty) {
        issues.add(ReportValidationIssue(
          'today_completed_empty',
          '$label 缺少今日完成情况，括号内必须有实际完成内容。',
        ));
      }

      if (isDuplicateDetail(task.completed, task.planned)) {
        issues.add(ReportValidationIssue(
          'detail_duplicate',
          '$label 的“今日完成情况”和“后续内容”是同一句话，属于重复。'
              '请把后续内容改写成明天或之后具体要做什么；'
              '用户原文没有后续内容时，planned 必须留空字符串。',
        ));
      }

      final percent = parsePercent(progress);
      if (percent == null) {
        unfinished.add((name: task.name, reason: '没有写进度，属于还在进行的工作'));
      } else if (percent < 100) {
        unfinished.add((name: task.name, reason: '进度只有 $percent%，还没做完'));
      } else if (task.planned.trim().isNotEmpty) {
        unfinished.add((name: task.name, reason: '写了后续内容，说明还没收尾'));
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

      if (isDuplicateDetail(task.completed, task.planned)) {
        issues.add(ReportValidationIssue(
          'tomorrow_detail_duplicate',
          '$label 的预计完成内容和附加说明重复了，请合并成一句。',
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
      // 一天最多推进 15 个百分点，且最高 95%：90% 的活明天就 100% 不符合实际。
      if (todayPercent != null && tomorrowPercent != null) {
        final cap = (todayPercent + maxDailyProgressStep).clamp(0, maxTomorrowPercent);
        if (tomorrowPercent > cap) {
          issues.add(ReportValidationIssue(
            'tomorrow_progress_jump',
            '$label 的预计进度 $tomorrowPercent% 比今日 $todayPercent% 推进太快，'
                '一天最多推进 $maxDailyProgressStep 个百分点，'
                '这里最多写“预计$cap%”。',
          ));
        }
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

    // 今日未完成的事项必须延续到明日计划，避免 AI 把明日计划留空。
    final tomorrowNames = [
      for (final task in report.tomorrowTasks) normalizeName(task.name),
    ].where((name) => name.isNotEmpty).toList();
    for (final item in unfinished) {
      final key = normalizeName(item.name);
      if (key.isEmpty) {
        continue;
      }
      final covered = tomorrowNames.any(
        (other) => other == key || other.contains(key) || key.contains(other),
      );
      if (!covered) {
        issues.add(ReportValidationIssue(
          'tomorrow_missing_unfinished',
          '今日“${item.name}”${item.reason}，属于未完成事项，'
              '必须继续出现在明日工作计划中，并写明明天预计做什么；'
              '只要今日存在未完成事项，明日计划就不能留空。',
        ));
      }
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
