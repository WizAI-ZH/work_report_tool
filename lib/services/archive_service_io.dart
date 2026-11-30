import 'dart:io';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/report_models.dart';

/// 把生成好的汇报归档成本地文件。
/// 归档目录可以指向 OneDrive / 企业网盘同步目录，团队即可从共享盘直接查看，
/// 这是不依赖企微管理员权限的"自动送达"路径。
class ArchiveService {
  /// [config.archiveDir] 为空时使用默认目录：文档/工作汇报归档。
  Future<String> resolveDirectory(SendConfig config) async {
    final custom = config.archiveDir.trim();
    if (custom.isNotEmpty) {
      final dir = Directory(custom);
      await dir.create(recursive: true);
      return dir.path;
    }
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, '工作汇报归档'));
    await dir.create(recursive: true);
    return dir.path;
  }

  /// 归档一条汇报，返回写入的文件路径。
  /// 同一天同一人重复生成时覆盖同名文件，避免产生一堆副本。
  Future<String> archive({
    required String user,
    required String department,
    required String date,
    required String content,
    SendConfig config = const SendConfig(),
  }) async {
    final dirPath = await resolveDirectory(config);
    final fileName = _fileName(user, department, date);
    final file = File(p.join(dirPath, fileName));
    await file.writeAsString(_markdown(user, department, date, content),
        flush: true);
    return file.path;
  }

  /// 读取归档目录里的历史文件名，供界面展示。
  Future<List<String>> listArchives(SendConfig config) async {
    final dirPath = await resolveDirectory(config);
    final files = <File>[];
    await for (final entity in Directory(dirPath).list()) {
      if (entity is File && entity.path.endsWith('.md')) {
        files.add(entity);
      }
    }
    files.sort((a, b) => b.path.compareTo(a.path));
    return files.map((file) => p.basename(file.path)).toList();
  }

  String _fileName(String user, String department, String date) {
    final safeUser = _safe(user);
    final safeDept = _safe(department);
    final safeDate = _safe(date);
    return '${safeDate}_${safeUser}_$safeDept.md';
  }

  String _safe(String value) {
    final trimmed = value.trim();
    final replaced = trimmed.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    return replaced.isEmpty ? '未填写' : replaced;
  }

  String _markdown(
    String user,
    String department,
    String date,
    String content,
  ) {
    final stamp = DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());
    return '''# $date 工作汇报

- 姓名：$user
- 部门：$department
- 归档时间：$stamp

---

$content
''';
  }
}
