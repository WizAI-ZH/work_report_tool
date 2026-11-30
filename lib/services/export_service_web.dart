import '../models/report_models.dart';
import 'summary_service.dart';

/// Web 端不支持写本地文件，导出退化为不可用。
class ExportService {
  Future<String> resolveDirectory(String directory) async => '';

  Future<String> exportMarkdown({
    required String month,
    required List<HistoryEntry> entries,
    List<MonthlyGoal> goals = const [],
    String directory = '',
  }) async {
    throw UnsupportedError('Web 端不支持导出到本地文件');
  }

  Future<String> exportCsv({
    required String month,
    required List<HistoryEntry> entries,
    String directory = '',
  }) async {
    throw UnsupportedError('Web 端不支持导出到本地文件');
  }
}
