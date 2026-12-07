import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:work_report_generator/models/report_models.dart';
import 'package:work_report_generator/services/ai_report_parser.dart';
import 'package:work_report_generator/services/ai_service.dart';
import 'package:work_report_generator/services/report_validator.dart';

AiGeneratedReport report({
  List<AiTaskItem>? today,
  List<AiTaskItem>? tomorrow,
  bool rest = false,
}) {
  return AiGeneratedReport(
    todayTasks: today ??
        const [
          AiTaskItem(name: '接口联调', progress: '100%', completed: '完成前后端联调'),
        ],
    tomorrowTasks: tomorrow ??
        const [
          AiTaskItem(name: '回归测试', progress: '预计80%', completed: '跑完主流程'),
        ],
    tomorrowIsRest: rest,
  );
}

void main() {
  group('AiReportParser', () {
    final parser = AiReportParser();

    test('解析标准 JSON 契约', () {
      final result = parser.parse(jsonEncode({
        'today': [
          {'name': '接口联调', 'progress': '100%', 'completed': '完成联调'},
        ],
        'tomorrow': [
          {'name': '回归测试', 'progress': '预计80%', 'content': '跑主流程'},
        ],
        'tomorrow_is_rest': false,
      }));

      expect(result.isValid, isTrue);
      expect(result.report!.todayTasks.single.name, '接口联调');
      expect(result.report!.tomorrowTasks.single.completed, '跑主流程');
      expect(result.fromTextFallback, isFalse);
    });

    test('容忍 ```json 围栏和前后解释', () {
      final result = parser.parse('''
好的，整理如下：
```json
{"today": [{"name": "A", "progress": "50%", "completed": "做了一半"}], "tomorrow": []}
```
''');
      expect(result.isValid, isTrue);
      expect(result.report!.todayTasks.single.name, 'A');
    });

    test('今日进度自动去掉“预计”', () {
      final result = parser.parse(jsonEncode({
        'today': [
          {'name': 'A', 'progress': '预计65%', 'completed': '推进中'},
        ],
      }));
      expect(result.report!.todayTasks.single.progress, '65%');
    });

    test('缺少两段结构时给出可回灌的错误', () {
      final result = parser.parse('这里只是一段普通文字');
      expect(result.isValid, isFalse);
      expect(result.error, isNotNull);
    });

    test('JSON 语法错误时降级纯文本解析', () {
      final result = parser.parse('''
1、今日工作完成情况：
a. 接口联调（100%，完成联调）
2、明日工作计划：
a. 回归测试（预计80%，跑主流程）
''');
      expect(result.isValid, isTrue);
      expect(result.fromTextFallback, isTrue);
      expect(result.report!.todayTasks.single.progress, '100%');
      expect(result.report!.tomorrowTasks.single.progress, '预计80%');
    });

    test('识别休息日', () {
      final result = parser.parse('''
1、今日工作完成情况：
a. 接口联调（100%，完成联调）
2、明日工作计划：
休息
''');
      expect(result.report!.tomorrowIsRest, isTrue);
      expect(result.report!.tomorrowTasks, isEmpty);
    });

    test('去编号与 Markdown 噪声', () {
      final result = parser.parse('''
1、今日工作完成情况：
a. **接口联调**（100%，完成联调……）
''');
      final task = result.report!.todayTasks.single;
      expect(task.name, '接口联调');
      expect(task.completed, isNot(contains('…')));
    });
  });

  group('ReportValidator', () {
    final validator = ReportValidator();

    test('合法报告通过校验', () {
      final result = validator.validate(report(), tomorrowMayBeRestDay: false);
      expect(result.isValid, isTrue, reason: result.feedback);
    });

    test('今日进度带“预计”被拒绝', () {
      final result = validator.validate(
        report(today: const [
          AiTaskItem(name: 'A', progress: '预计65%', completed: '推进'),
        ]),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isFalse);
      expect(
          result.issues.map((i) => i.code), contains('today_progress_format'));
    });

    test('占位词“无”被拒绝', () {
      final result = validator.validate(
        report(today: const [
          AiTaskItem(name: '无', progress: '0%', completed: '无'),
        ]),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code), contains('today_placeholder'));
    });

    test('省略号结尾被拒绝', () {
      final result = validator.validate(
        report(today: const [
          AiTaskItem(name: 'A', progress: '100%', completed: '完成联调……'),
        ]),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code), contains('ellipsis_tail'));
    });

    test('Markdown 标记被拒绝', () {
      final result = validator.validate(
        report(today: const [
          AiTaskItem(name: '**A**', progress: '100%', completed: '完成'),
        ]),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code), contains('markdown_noise'));
    });

    test('明日进度倒退被拒绝', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(name: 'A', progress: '80%', completed: '推进'),
          ],
          tomorrow: const [
            AiTaskItem(name: 'A', progress: '预计60%', completed: '继续'),
          ],
        ),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code), contains('progress_backwards'));
    });

    test('今日已 100% 且无后续，不应出现在明日', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(name: 'A', progress: '100%', completed: '完成'),
          ],
          tomorrow: const [
            AiTaskItem(name: 'A', progress: '预计100%', completed: '收尾'),
          ],
        ),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isFalse);
      expect(
          result.issues.map((i) => i.code), contains('completed_in_tomorrow'));
    });

    test('休息日仍带任务被拒绝', () {
      final result = validator.validate(
        report(rest: true),
        tomorrowMayBeRestDay: true,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code), contains('rest_with_tasks'));
    });

    test('日常持续性工作允许留空进度', () {
      final result = validator.validate(
        report(tomorrow: const [
          AiTaskItem(name: '技术支持', progress: '', completed: '处理临时问题'),
        ]),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isTrue, reason: result.feedback);
    });

    test('解释性废话被拒绝', () {
      final result = validator.validate(
        report(today: const [
          AiTaskItem(
              name: '接口联调', progress: '0%', completed: '用户原始输入未提供今日完成情况'),
        ]),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code), contains('meta_explanation'));
    });

    test('同名重复条目被拒绝', () {
      final result = validator.validate(
        report(today: const [
          AiTaskItem(name: '接口联调', progress: '60%', completed: '完成登录'),
          AiTaskItem(name: '接口联调', progress: '60%', completed: '完成登录'),
        ]),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code), contains('today_duplicate'));
    });

    test('用户没写进度的恒常性工作，不允许 AI 补 0%', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(
                name: '威智乐园优化', progress: '0%', completed: '继续优化任务开发并收集反馈'),
          ],
          tomorrow: const [],
        ),
        tomorrowMayBeRestDay: false,
        todaySource: '威智乐园优化（继续优化任务开发并收集反馈）',
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code),
          contains('today_progress_invented'));
    });

    test('用户没写进度时，留空进度可以通过', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(
                name: '威智乐园优化', progress: '', completed: '继续优化任务开发并收集反馈'),
          ],
          // 没写进度的持续工作也要带到明日，但同样不补进度。
          tomorrow: const [
            AiTaskItem(
                name: '威智乐园优化', progress: '', completed: '继续优化任务开发并收集反馈'),
          ],
        ),
        tomorrowMayBeRestDay: false,
        todaySource: '威智乐园优化（继续优化任务开发并收集反馈）',
        tomorrowSourceEmpty: true,
      );
      expect(result.isValid, isTrue, reason: result.feedback);
    });

    test('没写进度的持续工作没带到明日时给出提示', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(
                name: '威智乐园优化', progress: '', completed: '继续优化任务开发并收集反馈'),
          ],
          tomorrow: const [],
        ),
        tomorrowMayBeRestDay: false,
        todaySource: '威智乐园优化（继续优化任务开发并收集反馈）',
        tomorrowSourceEmpty: true,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code),
          contains('tomorrow_missing_unfinished'));
    });

    test('明日进度一天推进超过 15 个百分点时给出提示', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(
              name: '横琴省赛收尾',
              progress: '90%',
              completed: '已清点物资并运回仓库',
            ),
          ],
          tomorrow: const [
            AiTaskItem(
              name: '横琴省赛收尾',
              progress: '预计100%',
              completed: '完成收尾剩余工作',
            ),
          ],
        ),
        tomorrowMayBeRestDay: false,
        tomorrowSourceEmpty: true,
      );
      expect(result.isValid, isFalse);
      expect(
          result.issues.map((i) => i.code), contains('tomorrow_progress_jump'));
    });

    test('用户写了进度时，AI 不能省略', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(name: '接口联调', progress: '', completed: '完成主流程'),
          ],
          tomorrow: const [],
        ),
        tomorrowMayBeRestDay: false,
        todaySource: '接口联调（65%，完成主流程）',
      );
      expect(result.isValid, isFalse);
      expect(
          result.issues.map((i) => i.code), contains('today_progress_missing'));
    });

    test('完成情况与后续内容重复被拒绝', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(
              name: '威智乐园优化',
              progress: '',
              completed: '继续进行目前定下的优化任务开发',
              planned: '继续进行目前定下的优化任务开发',
            ),
          ],
          tomorrow: const [],
        ),
        tomorrowMayBeRestDay: false,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code), contains('detail_duplicate'));
    });

    test('sanitize 去掉重复内容，保证不会原样呈现', () {
      final sanitized = ReportValidator.sanitize(const AiGeneratedReport(
        todayTasks: [
          AiTaskItem(
            name: '威智乐园优化',
            progress: '',
            completed: '继续进行目前定下的优化任务开发，并持续收集反馈进行更新。'
                '，继续进行目前定下的优化任务开发，并持续收集反馈进行更新。',
          ),
        ],
        tomorrowTasks: [],
      ));
      final line = sanitized.todayTasks.single.toLine();
      expect(line, '威智乐园优化（继续进行目前定下的优化任务开发，并持续收集反馈进行更新。）');
    });

    test('sanitize 去掉只复述任务名的分句', () {
      final sanitized = ReportValidator.sanitize(const AiGeneratedReport(
        todayTasks: [
          AiTaskItem(
            name: '横琴省赛收尾',
            progress: '50%',
            completed: '横琴省赛收尾',
            planned: '成绩公布后解决相关问题',
          ),
        ],
        tomorrowTasks: [],
      ));
      expect(sanitized.todayTasks.single.toLine(), '横琴省赛收尾（50%，成绩公布后解决相关问题）');
    });

    test('sanitize 把明日进度收敛到一天最多推进 15 个百分点', () {
      final sanitized = ReportValidator.sanitize(const AiGeneratedReport(
        todayTasks: [
          AiTaskItem(name: '空天课程优化', progress: '90%', completed: '已适配教学系统'),
        ],
        tomorrowTasks: [
          AiTaskItem(name: '空天课程优化', progress: '预计100%', completed: '持续跟进客户反馈'),
        ],
      ));
      expect(sanitized.tomorrowTasks.single.progress, '预计95%');
    });

    test('今日有未完成事项时，明日计划不能为空', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(
              name: '横琴省赛收尾',
              progress: '50%',
              completed: '已将现场核心物资带回公司',
              planned: '成绩公布后解决相关问题',
            ),
          ],
          tomorrow: const [],
        ),
        tomorrowMayBeRestDay: false,
        tomorrowSourceEmpty: true,
      );
      expect(result.isValid, isFalse);
      expect(result.issues.map((i) => i.code),
          contains('tomorrow_missing_unfinished'));
    });

    test('未完成事项已带到明日时通过校验', () {
      final result = validator.validate(
        report(
          today: const [
            AiTaskItem(
              name: '横琴省赛收尾',
              progress: '50%',
              completed: '已将现场核心物资带回公司',
            ),
          ],
          tomorrow: const [
            AiTaskItem(
              name: '横琴省赛收尾',
              progress: '预计60%',
              completed: '成绩公布后解决相关问题',
            ),
          ],
        ),
        tomorrowMayBeRestDay: false,
        tomorrowSourceEmpty: true,
      );
      expect(result.isValid, isTrue, reason: result.feedback);
    });
  });

  group('AiService.generateStructured', () {
    const config = AiConfig(
      apiKey: 'test-key',
      apiUrl: 'https://api.example.com/v1/chat/completions',
      model: 'deepseek-v4.1-flash',
      availableModels: ['deepseek-v4.1-flash'],
    );

    test('首次输出不合规时携带错误重试并最终成功', () async {
      var calls = 0;
      final prompts = <String>[];
      final ai = AiService(
        client: MockClient((request) async {
          calls += 1;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final messages = body['messages'] as List;
          prompts.add((messages.last as Map)['content'] as String);
          final content = calls == 1
              ? jsonEncode({
                  'today': [
                    {'name': '无', 'progress': '预计65%', 'completed': '推进中'},
                  ],
                  'tomorrow': [],
                })
              : jsonEncode({
                  'today': [
                    {'name': '接口联调', 'progress': '65%', 'completed': '完成主流程联调'},
                  ],
                  'tomorrow': [
                    {'name': '接口联调', 'progress': '预计75%', 'content': '完成剩余联调'},
                  ],
                });
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': content},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final outcome = await ai.generateStructured(
        config: config,
        todayContent: '接口联调（65%，完成主流程）',
        tomorrowContent: '完成剩余联调',
        reportDate: '2026-08-26',
        tomorrowMayBeRestDay: false,
      );

      expect(calls, 2);
      expect(outcome.unresolvedIssues, isEmpty);
      expect(outcome.attempts, 2);
      expect(outcome.report.todayTasks.single.progress, '65%');
      // 第二次请求必须把第一次的问题回灌给模型。
      expect(prompts.last, contains('占位'));
    });

    test('连续不合规时回退本地整理，问题清单针对最终内容', () async {
      final ai = AiService(
        client: MockClient((request) async {
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': '完全不是 JSON'},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final outcome = await ai.generateStructured(
        config: config,
        todayContent: '接口联调（65%，完成主流程）',
        // 用户自己写的明日进度倒退，本地方案会保留它，并把问题告诉用户。
        tomorrowContent: '接口联调（预计20%，继续推进）',
        reportDate: '2026-08-26',
        tomorrowMayBeRestDay: false,
        maxAttempts: 2,
      );

      expect(outcome.fromLocalFallback, isTrue);
      // 回退后不再把“AI 输出不是 JSON”这种已丢弃内容的问题丢给用户。
      expect(outcome.unresolvedIssues, isNotEmpty);
      expect(outcome.unresolvedIssues.join(), contains('倒退'));
      expect(outcome.report.todayTasks, isNotEmpty);
      expect(outcome.report.todayTasks.single.name, contains('接口联调'));
    });

    test('AI 全部失败时，本地方案也会把今日未完成事项并入明日计划', () async {
      final ai = AiService(
        client: MockClient((request) async {
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': '完全不是 JSON'},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final outcome = await ai.generateStructured(
        config: config,
        todayContent: '横琴省赛收尾（90%，已清点物资并运回仓库）\n'
            '威智乐园软件优化（目前在进行本地化检查以及功能优化）',
        // 用户自己写了明日计划，也不能把今日未完成的事项挤掉。
        tomorrowContent: '肇庆培训场地布置（继续推进）',
        reportDate: '2026-12-07',
        tomorrowMayBeRestDay: false,
        maxAttempts: 1,
      );

      expect(outcome.fromLocalFallback, isTrue);
      final names = outcome.report.tomorrowTasks.map((t) => t.name).toList();
      expect(names, contains('肇庆培训场地布置'));
      expect(names, contains('横琴省赛收尾'));
      expect(names, contains('威智乐园软件优化'));
      expect(outcome.unresolvedIssues, isEmpty);

      // 括号里没写百分比时是工作内容，不能被当成进度吞掉。
      final ongoing = outcome.report.todayTasks
          .firstWhere((task) => task.name == '威智乐园软件优化');
      expect(ongoing.progress, isEmpty);
      expect(ongoing.completed, contains('本地化检查'));
      // 用户自己写的“继续推进”只出现一次，不能渲染成“继续推进，继续推进”。
      final tomorrowPlan = outcome.report.tomorrowTasks
          .firstWhere((task) => task.name == '肇庆培训场地布置');
      expect(tomorrowPlan.progress, isEmpty);
      expect(tomorrowPlan.completed, '继续推进');
    });

    test('接口不支持 response_format 时降级重试', () async {
      var calls = 0;
      final ai = AiService(
        client: MockClient((request) async {
          calls += 1;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body.containsKey('response_format')) {
            return http.Response(
              jsonEncode({
                'error': {'message': 'response_format is not supported'}
              }),
              400,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({
                      'today': [
                        {
                          'name': '接口联调',
                          'progress': '100%',
                          'completed': '完成联调',
                        }
                      ],
                      'tomorrow': [],
                    })
                  }
                }
              ]
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final outcome = await ai.generateStructured(
        config: config,
        todayContent: '接口联调（100%，完成联调）',
        tomorrowContent: '',
        reportDate: '2026-08-26',
        tomorrowMayBeRestDay: false,
      );

      expect(calls, 2);
      expect(outcome.unresolvedIssues, isEmpty);
      expect(outcome.report.todayTasks.single.name, '接口联调');
    });

    test('月度目标作为上下文进入 prompt', () async {
      String? captured;
      final ai = AiService(
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final messages = body['messages'] as List;
          captured = (messages.last as Map)['content'] as String;
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({
                      'today': [
                        {
                          'name': '月度目标A',
                          'progress': '100%',
                          'completed': '完成',
                        }
                      ],
                      'tomorrow': [],
                    })
                  }
                }
              ]
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      await ai.generateStructured(
        config: config,
        todayContent: '月度目标A（100%，完成）',
        tomorrowContent: '',
        reportDate: '2026-08-26',
        tomorrowMayBeRestDay: false,
        monthlyGoals: const [
          MonthlyGoal(
            id: 'g1',
            month: '2026-08',
            title: '完成平台重构',
            subGoals: [
              MonthlySubGoal(id: 's1', title: '接口层重构'),
            ],
            createdAt: '2026-08-01',
          ),
        ],
      );

      expect(captured, contains('完成平台重构'));
      expect(captured, contains('接口层重构'));
    });

    test('无 API Key 时直接本地整理', () async {
      final ai = AiService(
        client: MockClient((request) async {
          fail('无 API Key 不应该发起网络请求');
        }),
      );

      final outcome = await ai.generateStructured(
        config: AiConfig.defaults,
        todayContent: '接口联调（65%，完成主流程）',
        tomorrowContent: '完成剩余联调',
        reportDate: '2026-08-26',
        tomorrowMayBeRestDay: false,
      );

      expect(outcome.fromLocalFallback, isTrue);
      expect(outcome.attempts, 0);
      expect(outcome.report.todayTasks.single.progress, '65%');
    });

    test('AI 补进度并重复句子时，带着问题重试并输出干净结果', () async {
      var calls = 0;
      final prompts = <String>[];
      final ai = AiService(
        client: MockClient((request) async {
          calls += 1;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final messages = body['messages'] as List;
          prompts.add((messages.last as Map)['content'] as String);
          const duplicated = '继续进行目前定下的优化任务开发，并持续收集反馈进行更新。';
          final content = calls == 1
              ? jsonEncode({
                  'today': [
                    {
                      'name': '威智乐园优化',
                      'progress': '0%',
                      'completed': duplicated,
                      'planned': duplicated,
                    }
                  ],
                  'tomorrow': [],
                })
              : jsonEncode({
                  'today': [
                    {
                      'name': '威智乐园优化',
                      'progress': '',
                      'completed': duplicated,
                    }
                  ],
                  'tomorrow': [
                    {
                      'name': '威智乐园优化',
                      'content': '继续优化任务开发并收集反馈',
                    }
                  ],
                });
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': content},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final outcome = await ai.generateStructured(
        config: config,
        todayContent: '威智乐园优化（继续进行目前定下的优化任务开发，并持续收集反馈进行更新。）',
        tomorrowContent: '',
        reportDate: '2026-11-30',
        tomorrowMayBeRestDay: false,
      );

      expect(calls, 2);
      expect(outcome.unresolvedIssues, isEmpty);
      final task = outcome.report.todayTasks.single;
      expect(task.progress, isEmpty);
      expect(task.planned, isEmpty);
      expect(prompts.last, contains('没有写进度'));
    });
  });
}
