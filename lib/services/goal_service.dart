import 'package:intl/intl.dart';

import '../models/report_models.dart';
import 'storage_service.dart';

/// 月度目标的业务层：只管"取当月目标、增删改子目标"，不做 UI。
class GoalService {
  GoalService({StorageService? storage}) : _storage = storage ?? StorageService();

  final StorageService _storage;

  /// 生成月份 key，例如 2026-08。
  static String monthKey(DateTime date) => DateFormat('yyyy-MM').format(date);

  static String newId(String prefix) =>
      '${prefix}_${DateTime.now().microsecondsSinceEpoch}';

  Future<List<MonthlyGoal>> loadAll() => _storage.loadMonthlyGoals();

  /// 取指定月份的月度目标，按创建时间排序。
  Future<List<MonthlyGoal>> loadForMonth(String month) async {
    final goals = List<MonthlyGoal>.of(await _storage.loadMonthlyGoals());
    final filtered = goals.where((goal) => goal.month == month).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return filtered;
  }

  Future<List<MonthlyGoal>> loadForDate(DateTime date) =>
      loadForMonth(monthKey(date));

  Future<void> saveAll(List<MonthlyGoal> goals) =>
      _storage.saveMonthlyGoals(goals);

  /// 新增或更新（按 id 匹配）一条月度目标，返回更新后的全量列表。
  Future<List<MonthlyGoal>> upsert(MonthlyGoal goal) async {
    final goals = List<MonthlyGoal>.of(await _storage.loadMonthlyGoals());
    final index = goals.indexWhere((item) => item.id == goal.id);
    if (index >= 0) {
      goals[index] = goal;
    } else {
      goals.add(goal);
    }
    await _storage.saveMonthlyGoals(goals);
    return goals;
  }

  Future<List<MonthlyGoal>> remove(String id) async {
    final goals = List<MonthlyGoal>.of(await _storage.loadMonthlyGoals());
    goals.removeWhere((goal) => goal.id == id);
    await _storage.saveMonthlyGoals(goals);
    return goals;
  }

  /// 更新子目标名称/进度/状态，返回更新后的全量列表。
  Future<List<MonthlyGoal>> updateSubGoal(
    String goalId,
    String subGoalId, {
    String? title,
    String? progress,
    String? status,
    String? note,
  }) async {
    final goals = List<MonthlyGoal>.of(await _storage.loadMonthlyGoals());
    final goalIndex = goals.indexWhere((goal) => goal.id == goalId);
    if (goalIndex < 0) {
      return goals;
    }
    final goal = goals[goalIndex];
    final subGoals = goal.subGoals.map((sub) {
      if (sub.id != subGoalId) {
        return sub;
      }
      return sub.copyWith(
          title: title, progress: progress, status: status, note: note);
    }).toList();
    goals[goalIndex] = goal.copyWith(subGoals: subGoals);
    await _storage.saveMonthlyGoals(goals);
    return goals;
  }

  /// 把上个月的未完成子目标迁移到本月（跨月续接）。
  Future<int> rollOverFromPreviousMonth(String month) async {
    final goals = List<MonthlyGoal>.of(await _storage.loadMonthlyGoals());
    final target = DateTime.tryParse('$month-01');
    if (target == null) {
      return 0;
    }
    final previous = monthKey(DateTime(target.year, target.month - 1, 1));
    final unfinished = goals
        .where((goal) => goal.month == previous)
        .expand((goal) => goal.subGoals.where((sub) => !sub.isDone))
        .toList();
    if (unfinished.isEmpty) {
      return 0;
    }

    final existing = goals.where((goal) => goal.month == month).toList();
    var migrated = 0;
    for (final sub in unfinished) {
      final alreadyThere = existing.any((goal) =>
          goal.subGoals.any((item) => item.title.trim() == sub.title.trim()));
      if (alreadyThere) {
        continue;
      }
      goals.add(MonthlyGoal(
        id: newId('goal'),
        month: month,
        title: '从 $previous 延续',
        subGoals: [
          MonthlySubGoal(
            id: newId('sub'),
            title: sub.title,
            progress: sub.progress,
            note: sub.note,
          ),
        ],
        createdAt: DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now()),
      ));
      migrated += 1;
    }
    if (migrated > 0) {
      await _storage.saveMonthlyGoals(goals);
    }
    return migrated;
  }

  /// 汇总一个月的目标进度：子目标层面的整体完成率。
  static double overallCompletion(List<MonthlyGoal> goals) {
    final subs = goals.expand((goal) => goal.subGoals).toList();
    if (subs.isEmpty) {
      return 0;
    }
    return subs.where((sub) => sub.isDone).length / subs.length;
  }
}
