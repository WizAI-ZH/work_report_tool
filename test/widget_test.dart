import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:work_report_generator/main.dart';
import 'package:work_report_generator/models/report_models.dart';
import 'package:work_report_generator/services/archive_service.dart';
import 'package:work_report_generator/services/goal_service.dart';
import 'package:work_report_generator/services/keyboard_injector.dart';
import 'package:work_report_generator/services/storage_service.dart';
import 'package:work_report_generator/services/update_service.dart';
import 'package:work_report_generator/ui/goal_page.dart';
import 'package:work_report_generator/ui/send_settings_page.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('work_report_widget_test_');
    StorageService.debugBaseDirectory = tempDir;
    StorageService.skipLegacyImport = true;
    UpdateService.debugSkipNetwork = true;
    await StorageService(baseDirectory: tempDir).saveAiConfig(
      const AiConfig(
        apiKey: 'test-key',
        apiUrl: 'https://example.test/v1/chat/completions',
        model: 'test-model',
        availableModels: ['test-model'],
      ),
    );
  });

  tearDown(() async {
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } on FileSystemException {
      // Windows 上偶发文件句柄未释放，测试临时目录删不掉不影响结果。
    }
    StorageService.debugBaseDirectory = null;
    StorageService.skipLegacyImport = false;
    UpdateService.debugSkipNetwork = false;
  });

  testWidgets('home page starts and shows top-level actions', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const WorkReportApp());
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    await tester.pump();

    expect(find.text('威智工作汇报器'), findsOneWidget);
    expect(find.text('v1.3.6'), findsOneWidget);
    expect(find.byIcon(Icons.settings_suggest_outlined), findsOneWidget);
    expect(find.byIcon(Icons.flag_outlined), findsOneWidget);
    expect(find.byIcon(Icons.view_kanban_outlined), findsOneWidget);
    expect(find.byIcon(Icons.insights_outlined), findsOneWidget);
    expect(find.text('更多'), findsOneWidget);

    await tester.tap(find.text('更多'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('同步'), findsOneWidget);
    expect(find.text('模板'), findsOneWidget);
    expect(find.text('历史'), findsOneWidget);
    expect(find.text('发送设置'), findsOneWidget);
  });

  testWidgets('compact top bar keeps title visible and moves tools to menu',
      (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const WorkReportApp());
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    await tester.pump();

    expect(find.text('威智工作汇报器'), findsOneWidget);
    expect(find.text('v1.3.6'), findsOneWidget);
    expect(find.byIcon(Icons.system_update_alt), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    expect(find.byIcon(Icons.tune), findsNothing);

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('AI'), findsOneWidget);
    expect(find.text('同步'), findsOneWidget);
    expect(find.text('模板'), findsOneWidget);
    expect(find.text('历史'), findsOneWidget);
  });

  testWidgets('新增页面都能打开且不报布局错误', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const WorkReportApp());
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    await tester.pump();

    // 页面里有真实文件 IO + 加载动画，pumpAndSettle 会一直等下去，
    // 这里用 runAsync 让 IO 真正跑完，再手动推进几帧动画。
    Future<void> settle() async {
      await tester.pump();
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
    }

    // 不依赖具体返回按钮样式，直接弹栈，避免不同 AppBar 配置导致测试脆弱。
    void popPage() {
      final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
      navigator.pop();
    }

    // 月度目标
    await tester.tap(find.text('目标'));
    await settle();
    expect(find.text('月度目标'), findsOneWidget);
    expect(find.text('新建目标'), findsOneWidget);
    popPage();
    await settle();

    // 任务看板
    await tester.tap(find.text('看板'));
    await settle();
    expect(find.text('任务看板'), findsOneWidget);
    expect(find.text('新建任务'), findsOneWidget);
    popPage();
    await settle();

    // 历史与统计
    await tester.tap(find.text('统计'));
    await settle();
    expect(find.text('历史与统计'), findsOneWidget);
    expect(find.text('导出 CSV'), findsOneWidget);
    popPage();
    await settle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击月度子目标后模板填写区立刻出现对应行', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = StorageService(baseDirectory: tempDir);
    final now = DateTime.now();
    // testWidgets 的测试体运行在假时钟里，真实文件 IO 必须放在 runAsync 中才会完成。
    await tester.runAsync(() async {
      await storage.saveDraft({
        'user': '张三',
        'department': '研发部',
        'date': '${now.year.toString().padLeft(4, '0')}-'
            '${now.month.toString().padLeft(2, '0')}-'
            '${now.day.toString().padLeft(2, '0')}',
        'field_today_work': '电教省赛配套资料开发（50%，优化课件）',
      });
      await GoalService(storage: storage).upsert(MonthlyGoal(
        id: 'goal_test',
        month: GoalService.monthKey(now),
        title: '电教省赛3D空天项目',
        subGoals: const [
          MonthlySubGoal(id: 'sub_test', title: '空天课程优化'),
        ],
        createdAt: '2026-12-07 09:00:00',
      ));
    });

    await tester.pumpWidget(const WorkReportApp());
    // 启动时有十几次串行文件读取，每次都要让真实事件循环跑一会儿才能继续；
    // 条件不满足就多跑几轮，避免在不同机器上因为 IO 快慢而偶发失败。
    for (var i = 0; i < 120; i++) {
      await tester.pump();
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      if (find.text('模板填写').evaluate().isNotEmpty) {
        break;
      }
    }

    // 切到模板填写模式，此时今日工作只有一行。
    await tester.tap(find.text('模板填写'));
    await tester.pump();
    expect(find.text('电教省赛配套资料开发'), findsOneWidget);

    // 点击月度子目标，文本里追加的新行必须立刻在模板区显示出来。
    await tester.tap(find.text('空天课程优化'));
    await tester.pump();

    expect(find.text('空天课程优化'), findsWidgets);
    expect(find.text('待补充今日进展'), findsOneWidget);
    expect(find.text('“空天课程优化”已经在今日工作里了'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('修改子目标名称后列表显示新名称', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final service = GoalService(storage: StorageService(baseDirectory: tempDir));
    await tester.runAsync(() async {
      await service.upsert(const MonthlyGoal(
        id: 'goal_edit',
        month: '2026-12',
        title: '电教省赛3D空天项目',
        subGoals: [MonthlySubGoal(id: 'sub_edit', title: '接口层')],
        createdAt: '2026-12-01 09:00:00',
      ));
    });

    await tester.pumpWidget(MaterialApp(
      home: MonthlyGoalPage(service: service, initialMonth: '2026-12'),
    ));
    for (var i = 0; i < 60; i++) {
      await tester.pump();
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      if (find.text('接口层').evaluate().isNotEmpty) {
        break;
      }
    }

    await tester.tap(find.byIcon(Icons.more_vert).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑子目标').last);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '接口层与服务层');
    await tester.tap(find.text('保存'));
    // 保存后要等对话框关闭、落盘和重新加载都完成，不能只看某一帧的文案。
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('接口层与服务层'), findsOneWidget);
    final saved = await tester.runAsync(() => service.loadForMonth('2026-12'));
    expect(saved!.single.subGoals.single.title, '接口层与服务层');
    expect(saved.single.subGoals.single.id, 'sub_edit');
    expect(tester.takeException(), isNull);
  });

  testWidgets('发送设置页面可以独立渲染', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: SendSettingsPage(
        initial: const SendConfig(),
        archive: ArchiveService(),
        injector: KeyboardInjector(),
      ),
    ));
    await tester.pump();

    expect(find.text('本地归档'), findsOneWidget);
    expect(find.text('每日定时提醒'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
