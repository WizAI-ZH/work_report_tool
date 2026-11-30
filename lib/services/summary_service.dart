import 'package:intl/intl.dart';

import '../models/report_models.dart';
import 'report_service.dart';
import 'storage_service.dart';

class HistoryEntry {
  const HistoryEntry({required this.token, required this.record});

  final String token;
  final ReportRecord record;

  String get date => record.date;
}

/// 月度统计结果。
class MonthlySummary {
  const MonthlySummary({
    required this.month,
    required this.reportDays,
    required this.currentStreak,
    required this.totalTasks,
    required this.completedTasks,
    required this.dailyCounts,
    required this.goalSubGoalCount,
    required this.goalDoneCount,
  });

  final String month;

  /// 当月有汇报的天数。
  final int reportDays;

  /// 截至今天的连续汇报天数。
  final int currentStreak;

  /// 当月解析出的任务总条数 / 其中 100% 完成的条数。
  final int totalTasks;
  final int completedTasks;

  /// 当月每天的汇报条数，index 0 = 1 号。
  final List<int> dailyCounts;

  final int goalSubGoalCount;
  final int goalDoneCount;

  double get taskCompletionRate =>
      totalTasks == 0 ? 0 : completedTasks / totalTasks;

  double get goalCompletionRate =>
      goalSubGoalCount == 0 ? 0 : goalDoneCount / goalSubGoalCount;

  bool get isEmpty =>
      reportDays == 0 && totalTasks == 0 && goalSubGoalCount == 0;
}

/// 历史与统计：把散落的 JSON 记录聚合成可检索、可统计的视图。
class SummaryService {
  SummaryService({StorageService? storage, ReportService? reports})
      : _storage = storage ?? StorageService(),
        _reports = reports ?? ReportService();

  final StorageService _storage;
  final ReportService _reports;

  Future<List<HistoryEntry>> loadAll() async {
    final tokens = await _storage.loadHistoryTokens();
    final entries = <HistoryEntry>[];
    for (final token in tokens) {
      final record = await _storage.loadHistoryDetail(token);
      if (record != null) {
        entries.add(HistoryEntry(token: token, record: record));
      }
    }
    entries.sort((a, b) => b.record.date.compareTo(a.record.date));
    return entries;
  }

  /// 关键词 + 日期范围检索。关键词为空表示只按日期过滤。
  List<HistoryEntry> search(
    List<HistoryEntry> entries, {
    String keyword = '',
    DateTime? from,
    DateTime? to,
  }) {
    final needle = keyword.trim().toLowerCase();
    return entries.where((entry) {
      final record = entry.record;
      if (needle.isNotEmpty) {
        final haystack = [
          record.user,
          record.department,
          record.date,
          record.report,
          ...record.fields.values,
        ].join('\n').toLowerCase();
        if (!haystack.contains(needle)) {
          return false;
        }
      }
      final date = DateTime.tryParse(record.date);
      if (from != null) {
        if (date == null || date.isBefore(DateTime(from.year, from.month, from.day))) {
          return false;
        }
      }
      if (to != null) {
        if (date == null || date.isAfter(DateTime(to.year, to.month, to.day))) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  Future<MonthlySummary> monthlySummary(
    String month, {
    List<MonthlyGoal> goals = const [],
    DateTime? now,
    List<HistoryEntry>? preloaded,
  }) async {
    final entries = preloaded ?? await loadAll();
    final today = now ?? DateTime.now();
    final monthEntries =
        entries.where((entry) => entry.record.date.startsWith(month)).toList();

    final dates = monthEntries.map((entry) => entry.record.date).toSet();
    final year = int.tryParse(month.split('-').first) ?? today.year;
    final monthNumber = int.tryParse(month.split('-').last) ?? today.month;
    final daysInMonth = DateTime(year, monthNumber + 1, 0).day;
    final dailyCounts = List<int>.filled(daysInMonth, 0);
    for (final entry in monthEntries) {
      final day = int.tryParse(entry.record.date.split('-').last);
      if (day != null && day >= 1 && day <= daysInMonth) {
        dailyCounts[day - 1] += 1;
      }
    }

    var totalTasks = 0;
    var completedTasks = 0;
    for (final entry in monthEntries) {
      for (final value in entry.record.fields.values) {
        for (final line in value.split('\n')) {
          final parsed = _reports.parseTaskInput(line);
          if (parsed == null) {
            continue;
          }
          final progress = parsed['progress']?.trim() ?? '';
          final name = parsed['name']?.trim() ?? '';
          if (name.isEmpty) {
            continue;
          }
          totalTasks += 1;
          if (_isFullProgress(progress)) {
            completedTasks += 1;
          }
        }
      }
    }

    final allSubGoals = goals.expand((goal) => goal.subGoals).toList();

    return MonthlySummary(
      month: month,
      reportDays: dates.length,
      currentStreak: computeStreak(
        entries.map((entry) => entry.record.date).toSet(),
        now: today,
      ),
      totalTasks: totalTasks,
      completedTasks: completedTasks,
      dailyCounts: dailyCounts,
      goalSubGoalCount: allSubGoals.length,
      goalDoneCount: allSubGoals.where((sub) => sub.isDone).length,
    );
  }

  bool _isFullProgress(String progress) {
    final normalized = progress.replaceAll(RegExp(r'\s+'), '');
    return normalized == '100%' ||
        normalized == '预计100%' ||
        normalized == '预计完成100%';
  }

  /// 连续汇报天数：今天有记录从今天数，否则若昨天有记录从昨天数，其余为 0。
  static int computeStreak(Set<String> dates, {DateTime? now}) {
    if (dates.isEmpty) {
      return 0;
    }
    final formatter = DateFormat('yyyy-MM-dd');
    var cursor = now ?? DateTime.now();
    var cursorKey = formatter.format(cursor);
    if (!dates.contains(cursorKey)) {
      cursor = cursor.subtract(const Duration(days: 1));
      cursorKey = formatter.format(cursor);
      if (!dates.contains(cursorKey)) {
        return 0;
      }
    }
    var streak = 0;
    while (dates.contains(formatter.format(cursor))) {
      streak += 1;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return streak;
  }
}
