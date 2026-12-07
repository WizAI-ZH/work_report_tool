import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:work_report_generator/models/report_models.dart';
import 'package:work_report_generator/services/goal_service.dart';
import 'package:work_report_generator/services/storage_service.dart';
import 'package:work_report_generator/services/summary_service.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('work_report_goal_test_');
    StorageService.debugBaseDirectory = tempDir;
    StorageService.skipLegacyImport = true;
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
    StorageService.debugBaseDirectory = null;
    StorageService.skipLegacyImport = false;
  });

  group('GoalService', () {
    test('新增月度目标并按月查询', () async {
      final service = GoalService(storage: StorageService(baseDirectory: tempDir));
      await service.upsert(const MonthlyGoal(
        id: 'g1',
        month: '2026-08',
        title: '完成重构',
        subGoals: [
          MonthlySubGoal(id: 's1', title: '接口层'),
          MonthlySubGoal(id: 's2', title: 'UI 层'),
        ],
        createdAt: '2026-08-01 09:00:00',
      ));
      await service.upsert(const MonthlyGoal(
        id: 'g2',
        month: '2026-09',
        title: '下月目标',
        subGoals: [],
        createdAt: '2026-09-01 09:00:00',
      ));

      final august = await service.loadForMonth('2026-08');
      expect(august.length, 1);
      expect(august.single.subGoals.length, 2);
      expect(GoalService.monthKey(DateTime(2026, 8, 15)), '2026-08');
    });

    test('更新子目标状态并计算完成率', () async {
      final service = GoalService(storage: StorageService(baseDirectory: tempDir));
      await service.upsert(const MonthlyGoal(
        id: 'g1',
        month: '2026-08',
        title: '完成重构',
        subGoals: [
          MonthlySubGoal(id: 's1', title: '接口层'),
          MonthlySubGoal(id: 's2', title: 'UI 层'),
        ],
        createdAt: '2026-08-01 09:00:00',
      ));

      await service.updateSubGoal('g1', 's1', status: 'done', progress: '100%');
      final goals = await service.loadForMonth('2026-08');
      expect(goals.single.doneCount, 1);
      expect(goals.single.completionRate, 0.5);
      expect(GoalService.overallCompletion(goals), 0.5);
    });

    test('修改子目标名称后保存生效', () async {
      final service = GoalService(storage: StorageService(baseDirectory: tempDir));
      await service.upsert(const MonthlyGoal(
        id: 'g1',
        month: '2026-08',
        title: '完成重构',
        subGoals: [
          MonthlySubGoal(id: 's1', title: '接口层', progress: '40%'),
        ],
        createdAt: '2026-08-01 09:00:00',
      ));

      await service.updateSubGoal('g1', 's1',
          title: '接口层与服务层', progress: '60%');
      final goals = await service.loadForMonth('2026-08');

      expect(goals.single.subGoals.single.title, '接口层与服务层');
      expect(goals.single.subGoals.single.progress, '60%');
      expect(goals.single.subGoals.single.id, 's1');
    });

    test('删除目标', () async {
      final service = GoalService(storage: StorageService(baseDirectory: tempDir));
      await service.upsert(const MonthlyGoal(
        id: 'g1',
        month: '2026-08',
        title: 'A',
        subGoals: [],
        createdAt: '2026-08-01',
      ));
      await service.remove('g1');
      expect(await service.loadForMonth('2026-08'), isEmpty);
    });

    test('上月未完成子目标迁移到本月且不重复', () async {
      final service = GoalService(storage: StorageService(baseDirectory: tempDir));
      await service.upsert(const MonthlyGoal(
        id: 'g1',
        month: '2026-08',
        title: '八月',
        subGoals: [
          MonthlySubGoal(id: 's1', title: '未完成项'),
          MonthlySubGoal(id: 's2', title: '已完成项', status: 'done'),
        ],
        createdAt: '2026-08-01',
      ));

      final migrated = await service.rollOverFromPreviousMonth('2026-09');
      expect(migrated, 1);
      final september = await service.loadForMonth('2026-09');
      expect(september.single.subGoals.single.title, '未完成项');

      final again = await service.rollOverFromPreviousMonth('2026-09');
      expect(again, 0, reason: '已迁移过的不应重复迁移');
    });
  });

  group('SummaryService', () {
    test('连续汇报天数：今天有记录从今天算', () {
      final now = DateTime(2026, 8, 26);
      final dates = {'2026-08-26', '2026-08-25', '2026-08-24', '2026-08-22'};
      expect(SummaryService.computeStreak(dates, now: now), 3);
    });

    test('连续汇报天数：今天未填但昨天填了，从昨天算', () {
      final now = DateTime(2026, 8, 26);
      final dates = {'2026-08-25', '2026-08-24'};
      expect(SummaryService.computeStreak(dates, now: now), 2);
    });

    test('连续汇报天数：中断超过一天归零', () {
      final now = DateTime(2026, 8, 26);
      expect(SummaryService.computeStreak({'2026-08-20'}, now: now), 0);
    });

    test('关键词与日期范围检索', () {
      final service = SummaryService(storage: StorageService(baseDirectory: tempDir));
      final entries = [
        const HistoryEntry(
          token: 'a',
          record: ReportRecord(
            user: '张三',
            department: '研发',
            date: '2026-08-01',
            fields: {'today_work': '接口联调（100%，完成）'},
            report: '汇报A',
          ),
        ),
        const HistoryEntry(
          token: 'b',
          record: ReportRecord(
            user: '李四',
            department: '设计',
            date: '2026-08-20',
            fields: {'today_work': '视觉走查（100%，完成）'},
            report: '汇报B',
          ),
        ),
      ];

      expect(service.search(entries, keyword: '接口').length, 1);
      expect(service.search(entries, keyword: '张三').single.token, 'a');
      final ranged = service.search(
        entries,
        from: DateTime(2026, 8, 10),
        to: DateTime(2026, 8, 31),
      );
      expect(ranged.single.token, 'b');
    });

    test('月度统计汇总天数、任务完成率与目标进度', () async {
      final storage = StorageService(baseDirectory: tempDir);
      await storage.saveReport(
        't1',
        const ReportRecord(
          user: '张三',
          department: '研发',
          date: '2026-08-25',
          fields: {
            'today_work': '接口联调（100%，完成）\n性能优化（50%，进行中）',
          },
          report: 'r1',
        ),
      );
      await storage.saveReport(
        't2',
        const ReportRecord(
          user: '张三',
          department: '研发',
          date: '2026-08-26',
          fields: {'today_work': '测试（100%，完成）'},
          report: 'r2',
        ),
      );

      final service = SummaryService(storage: storage);
      final summary = await service.monthlySummary(
        '2026-08',
        now: DateTime(2026, 8, 26),
        goals: const [
          MonthlyGoal(
            id: 'g1',
            month: '2026-08',
            title: '目标',
            subGoals: [
              MonthlySubGoal(id: 's1', title: 'A', status: 'done'),
              MonthlySubGoal(id: 's2', title: 'B'),
            ],
            createdAt: '2026-08-01',
          ),
        ],
      );

      expect(summary.reportDays, 2);
      expect(summary.totalTasks, 3);
      expect(summary.completedTasks, 2);
      expect(summary.taskCompletionRate, closeTo(2 / 3, 0.001));
      expect(summary.dailyCounts[24], 1);
      expect(summary.dailyCounts[25], 1);
      expect(summary.goalSubGoalCount, 2);
      expect(summary.goalDoneCount, 1);
    });
  });
}
