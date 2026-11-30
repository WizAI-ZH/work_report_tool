import 'dart:io';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/report_models.dart';
import 'report_service.dart';
import 'summary_service.dart';

/// 导出汇报为 Markdown / CSV，方便归档或交给上级汇总。
class ExportService {
  ExportService({ReportService? reports}) : _reports = reports ?? ReportService();

  final ReportService _reports;

  Future<String> resolveDirectory(String directory) async {
    final custom = directory.trim();
    if (custom.isNotEmpty) {
      final dir = Directory(custom);
      await dir.create(recursive: true);
      return dir.path;
    }
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, '工作汇报导出'));
    await dir.create(recursive: true);
    return dir.path;
  }

  Future<String> exportMarkdown({
    required String month,
    required List<HistoryEntry> entries,
    List<MonthlyGoal> goals = const [],
    String directory = '',
  }) async {
    final dirPath = await resolveDirectory(directory);
    final file = File(p.join(dirPath, '工作汇报_$month.md'));
    await file.writeAsString(_buildMarkdown(month, entries, goals),
        flush: true);
    return file.path;
  }

  Future<String> exportCsv({
    required String month,
    required List<HistoryEntry> entries,
    String directory = '',
  }) async {
    final dirPath = await resolveDirectory(directory);
    final file = File(p.join(dirPath, '工作汇报_$month.csv'));
    final buffer = StringBuffer();
    buffer.writeln('日期,姓名,部门,任务,进度,完成情况,后续计划');
    final sorted = [...entries]
      ..sort((a, b) => a.record.date.compareTo(b.record.date));
    for (final entry in sorted) {
      final record = entry.record;
      final rows = <List<String>>[];
      for (final value in record.fields.values) {
        for (final line in value.split('\n')) {
          final parsed = _reports.parseTaskInput(line);
          if (parsed == null) {
            continue;
          }
          rows.add([
            record.date,
            record.user,
            record.department,
            parsed['name'] ?? '',
            parsed['progress'] ?? '',
            parsed['completed'] ?? '',
            parsed['planned'] ?? '',
          ]);
        }
      }
      if (rows.isEmpty) {
        rows.add([record.date, record.user, record.department, '', '', '', '']);
      }
      for (final row in rows) {
        buffer.writeln(row.map(_csvCell).join(','));
      }
    }
    // 加 BOM，避免 Excel 打开中文乱码。
    await file.writeAsString('\uFEFF$buffer', flush: true);
    return file.path;
  }

  String _csvCell(String value) {
    final text = value.replaceAll('"', '""').replaceAll('\n', ' ');
    return '"$text"';
  }

  String _buildMarkdown(
    String month,
    List<HistoryEntry> entries,
    List<MonthlyGoal> goals,
  ) {
    final buffer = StringBuffer();
    buffer.writeln('# 工作汇报汇总 $month');
    buffer.writeln();
    buffer.writeln('导出时间：${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}');
    buffer.writeln();

    if (goals.isNotEmpty) {
      buffer.writeln('## 月度目标');
      buffer.writeln();
      for (final goal in goals) {
        buffer.writeln('### ${goal.title}（完成 ${goal.doneCount}/${goal.subGoalCount}）');
        for (final sub in goal.subGoals) {
          final mark = sub.isDone ? 'x' : ' ';
          final progress = sub.progress.trim().isEmpty ? '' : ' — ${sub.progress}';
          buffer.writeln('- [$mark] ${sub.title}$progress');
        }
        buffer.writeln();
      }
    }

    buffer.writeln('## 每日汇报');
    buffer.writeln();
    final sorted = [...entries]
      ..sort((a, b) => a.record.date.compareTo(b.record.date));
    for (final entry in sorted) {
      final record = entry.record;
      buffer.writeln('### ${record.date}　${record.user}　${record.department}');
      buffer.writeln();
      buffer.writeln('```text');
      buffer.writeln(record.report.trim());
      buffer.writeln('```');
      buffer.writeln();
    }
    if (sorted.isEmpty) {
      buffer.writeln('本月还没有汇报记录。');
    }
    return buffer.toString();
  }
}
