import '../models/report_models.dart';

/// Web 端没有本地文件系统，归档退化为不可用。
class ArchiveService {
  Future<String> resolveDirectory(SendConfig config) async => '';

  Future<String> archive({
    required String user,
    required String department,
    required String date,
    required String content,
    SendConfig config = const SendConfig(),
  }) async {
    throw UnsupportedError('Web 端不支持本地归档，请使用桌面端或手机端');
  }

  Future<List<String>> listArchives(SendConfig config) async => const [];
}
