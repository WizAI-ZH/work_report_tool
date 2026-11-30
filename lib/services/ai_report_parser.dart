import 'dart:convert';

import '../models/report_models.dart';

class AiParseResult {
  const AiParseResult({
    this.report,
    this.error,
    this.fromTextFallback = false,
  });

  final AiGeneratedReport? report;

  /// 解析失败原因，可直接回灌给 AI 要求重写。
  final String? error;

  /// 是否走了"纯文本 → 结构化"的降级路径。
  final bool fromTextFallback;

  bool get isValid => report != null;
}

/// 把 AI 返回的原始文本解析成结构化结果。
/// 设计原则：对**格式变体**宽容（围栏、多余解释、字段别名、条目是字符串还是对象），
/// 对**业务规则**严格交给 [ReportValidator] 判断。
class AiReportParser {
  static const todayKeys = [
    'today',
    'today_tasks',
    'todayTasks',
    'today_work',
    'todayWork',
    '今日工作完成情况',
    '今日工作',
  ];
  static const tomorrowKeys = [
    'tomorrow',
    'tomorrow_tasks',
    'tomorrowTasks',
    'tomorrow_plan',
    'tomorrowPlan',
    '明日工作计划',
    '明日计划',
  ];
  static const restKeys = [
    'tomorrow_is_rest',
    'tomorrowIsRest',
    'rest',
    'is_rest',
  ];

  AiParseResult parse(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      return const AiParseResult(error: '返回内容为空，请重新输出完整的 JSON。');
    }

    final jsonText = _extractJsonObject(text);
    if (jsonText != null) {
      try {
        final decoded = jsonDecode(jsonText);
        if (decoded is Map) {
          final report = _fromMap(decoded.cast<String, dynamic>());
          if (report != null) {
            return AiParseResult(report: report);
          }
          return const AiParseResult(
            error: 'JSON 里没有识别到 today / tomorrow 字段，'
                '必须严格按 {"today": [...], "tomorrow": [...]} 输出。',
          );
        }
        if (decoded is List) {
          final report = _fromMap({'today': decoded});
          if (report != null) {
            return AiParseResult(report: report);
          }
        }
      } catch (error) {
        // JSON 语法错误：继续尝试文本降级，若也失败则把语法问题回灌。
        final fallback = _parsePlainText(text);
        if (fallback != null) {
          return AiParseResult(report: fallback, fromTextFallback: true);
        }
        return AiParseResult(error: 'JSON 语法错误（$error），请输出合法 JSON，不要带注释或尾逗号。');
      }
    }

    final fallback = _parsePlainText(text);
    if (fallback != null) {
      return AiParseResult(report: fallback, fromTextFallback: true);
    }
    return const AiParseResult(
      error: '既不是合法 JSON，也找不到“今日工作完成情况 / 明日工作计划”两段结构，'
          '请严格按约定 JSON 结构重新输出。',
    );
  }

  /// 从可能带围栏或前后解释的文本里抠出 JSON 对象。
  String? _extractJsonObject(String text) {
    var cleaned = text;
    final fence = RegExp(r'```(?:json|JSON)?\s*([\s\S]*?)\s*```');
    final fenceMatch = fence.firstMatch(cleaned);
    if (fenceMatch != null) {
      cleaned = fenceMatch.group(1)!.trim();
    }
    final start = cleaned.indexOf('{');
    final end = cleaned.lastIndexOf('}');
    if (start >= 0 && end > start) {
      return cleaned.substring(start, end + 1);
    }
    final arrayStart = cleaned.indexOf('[');
    final arrayEnd = cleaned.lastIndexOf(']');
    if (arrayStart >= 0 && arrayEnd > arrayStart) {
      return cleaned.substring(arrayStart, arrayEnd + 1);
    }
    return null;
  }

  AiGeneratedReport? _fromMap(Map<String, dynamic> json) {
    final todayRaw = _firstValue(json, todayKeys);
    final tomorrowRaw = _firstValue(json, tomorrowKeys);
    if (todayRaw == null && tomorrowRaw == null) {
      // 兼容 {"report": "1、今日工作完成情况：..."} 这种纯文本包裹。
      final nested = json['report'] ?? json['content'] ?? json['text'];
      if (nested is String) {
        return _parsePlainText(nested);
      }
      return null;
    }

    final tomorrowIsRest = _readRestFlag(json) ||
        (tomorrowRaw is String && _looksLikeRest(tomorrowRaw));

    return AiGeneratedReport(
      todayTasks: _toTaskList(todayRaw, isTomorrow: false),
      tomorrowTasks: tomorrowIsRest ? const [] : _toTaskList(tomorrowRaw, isTomorrow: true),
      tomorrowIsRest: tomorrowIsRest,
    );
  }

  dynamic _firstValue(Map<String, dynamic> json, List<String> keys) {
    for (final key in keys) {
      if (json.containsKey(key)) {
        return json[key];
      }
    }
    return null;
  }

  bool _readRestFlag(Map<String, dynamic> json) {
    for (final key in restKeys) {
      final value = json[key];
      if (value is bool) {
        return value;
      }
      if (value is String) {
        final normalized = value.trim().toLowerCase();
        if (normalized == 'true' || normalized == '是' || normalized == 'rest') {
          return true;
        }
      }
    }
    return false;
  }

  bool _looksLikeRest(String value) {
    final normalized = value.trim().replaceAll(RegExp(r'[。.！!；;\s]'), '');
    return normalized == '休息';
  }

  List<AiTaskItem> _toTaskList(dynamic raw, {required bool isTomorrow}) {
    if (raw == null) {
      return const [];
    }
    if (raw is String) {
      return parseTaskLines(raw, isTomorrow: isTomorrow);
    }
    if (raw is Map) {
      // 兼容 {"a": "任务（100%，完成）"} 这种以编号为 key 的写法。
      return _toTaskList(
        raw.values.map((value) => '$value').join('\n'),
        isTomorrow: isTomorrow,
      );
    }
    if (raw is List) {
      final tasks = <AiTaskItem>[];
      for (final item in raw) {
        if (item is String) {
          final parsed = parseTaskLines(item, isTomorrow: isTomorrow);
          tasks.addAll(parsed);
        } else if (item is Map) {
          final map = item.cast<String, dynamic>();
          final task = _taskFromMap(map, isTomorrow: isTomorrow);
          if (task != null) {
            tasks.add(task);
          }
        }
      }
      return tasks;
    }
    return const [];
  }

  AiTaskItem? _taskFromMap(Map<String, dynamic> map, {required bool isTomorrow}) {
    final name = _cleanName(_firstString(map, ['name', 'task', 'title', 'item', '任务名', '工作事项']));
    if (name.isEmpty) {
      return null;
    }
    final progress = _firstString(map, ['progress', 'percent', '进度']).trim();
    final completed = _firstString(
      map,
      isTomorrow
          ? ['completed', 'expect', 'planned', 'content', 'detail', '预计完成内容', '预计完成的工作']
          : ['completed', 'current', 'detail', 'content', '完成情况', '当前完成'],
    ).trim();
    final planned = _firstString(
      map,
      ['planned', 'follow_up', 'followup', 'next', 'remaining', '后续', '预计后续完成内容'],
    ).trim();

    return AiTaskItem(
      name: name,
      progress: _cleanProgress(progress, isTomorrow: isTomorrow),
      completed: _cleanText(completed),
      planned: _cleanText(planned),
    );
  }

  String _firstString(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value != null && '$value'.trim().isNotEmpty) {
        return '$value';
      }
    }
    return '';
  }

  /// 解析纯文本形式的两段汇报。
  AiGeneratedReport? _parsePlainText(String text) {
    final todayMatch = RegExp(
      r'1[、.．]\s*今日工作完成情况[；:：]?\s*([\s\S]*?)(?=2[、.．]\s*明日工作计划|$)',
    ).firstMatch(text);
    final tomorrowMatch = RegExp(
      r'2[、.．]\s*明日工作计划[；:：]?\s*([\s\S]*)',
    ).firstMatch(text);

    if (todayMatch == null && tomorrowMatch == null) {
      return null;
    }

    final todayBody = todayMatch?.group(1) ?? '';
    final tomorrowBody = tomorrowMatch?.group(1) ?? '';
    final tomorrowIsRest = _looksLikeRest(tomorrowBody);

    return AiGeneratedReport(
      todayTasks: parseTaskLines(todayBody, isTomorrow: false),
      tomorrowTasks:
          tomorrowIsRest ? const [] : parseTaskLines(tomorrowBody, isTomorrow: true),
      tomorrowIsRest: tomorrowIsRest,
    );
  }

  List<AiTaskItem> parseTaskLines(String body, {required bool isTomorrow}) {
    final tasks = <AiTaskItem>[];
    for (final rawLine in body.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('```')) {
        continue;
      }
      final withoutBullet = line
          .replaceFirst(RegExp(r'^[a-zA-Z]{1,2}[.、]\s*'), '')
          .replaceFirst(RegExp(r'^\d+[、.．]\s*'), '')
          .replaceFirst(RegExp(r'^[①②③④⑤⑥⑦⑧⑨⑩]\s*'), '')
          .trim();
      if (withoutBullet.isEmpty) {
        continue;
      }
      // 用户在输入框里贴了整段汇报（含小节标题）时，标题行不能当成任务。
      if (RegExp(r'^(今日工作完成情况|明日工作计划)[：:]?$')
          .hasMatch(withoutBullet)) {
        continue;
      }
      if (isTomorrow && _looksLikeRest(withoutBullet)) {
        continue;
      }

      final match =
          RegExp(r'^(.*?)\s*[（(]([^）)]*)[）)]\s*$').firstMatch(withoutBullet);
      if (match == null) {
        tasks.add(AiTaskItem(name: _cleanName(withoutBullet)));
        continue;
      }
      final name = _cleanName(match.group(1)!);
      if (name.isEmpty) {
        continue;
      }
      final parts = match
          .group(2)!
          .split(RegExp(r'[,，]'))
          .map((part) => part.trim())
          .where((part) => part.isNotEmpty)
          .toList();
      tasks.add(AiTaskItem(
        name: name,
        progress: parts.isNotEmpty
            ? _cleanProgress(parts[0], isTomorrow: isTomorrow)
            : '',
        completed: parts.length > 1 ? _cleanText(parts[1]) : '',
        planned: parts.length > 2 ? _cleanText(parts.sublist(2).join('，')) : '',
      ));
    }
    return tasks;
  }

  String _cleanName(String value) {
    return _cleanText(value)
        .replaceFirst(RegExp(r'^[a-zA-Z]{1,2}[.、]\s*'), '')
        .replaceFirst(RegExp(r'^\d+[、.．]\s*'), '')
        .replaceFirst(RegExp(r'^[①②③④⑤⑥⑦⑧⑨⑩]\s*'), '')
        .replaceAll(RegExp(r'\*\*|__'), '')
        .trim();
  }

  String _cleanText(String value) {
    var text = value
        .replaceAll(RegExp(r'\*\*|__'), '')
        .replaceAll(RegExp(r'^\s*[-*#]+\s*'), '')
        .trim();
    text = text.replaceAll(RegExp(r'[。.；;，,]?\s*(…+|\.{3,})\s*$'), '');
    text = text.replaceAll(RegExp(r'^[；;，,：:、\s]+'), '');
    return text.trim();
  }

  /// 进度归一化：今日去掉"预计"，明日补上"预计"，非法格式原样保留交给校验器报错。
  String _cleanProgress(String value, {required bool isTomorrow}) {
    var text = value.trim().replaceAll(RegExp(r'\s+'), '');
    if (text.isEmpty) {
      return '';
    }
    text = text
        .replaceAll('预计完成', '')
        .replaceAll('预计', '')
        .replaceAll('大约', '')
        .replaceAll('约', '');
    final percentMatch = RegExp(r'(\d{1,3})\s*%').firstMatch(text);
    if (percentMatch == null) {
      // 没有百分比的描述性文字（如"持续跟进中"）不算进度，交给校验器判断。
      return value.trim();
    }
    final percent = percentMatch.group(1)!;
    if (isTomorrow) {
      return '预计$percent%';
    }
    // 今日进度严禁"预计"，即便原文带也要去掉。
    return '$percent%';
  }
}
