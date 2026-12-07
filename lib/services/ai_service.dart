import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/report_models.dart';
import 'ai_report_parser.dart';
import 'report_service.dart';
import 'report_validator.dart';

/// 结构化生成的结果。[unresolvedIssues] 非空说明最终结果仍有格式问题，
/// 调用方需要提示用户手工确认。
class AiGenerationOutcome {
  const AiGenerationOutcome({
    required this.report,
    required this.fromLocalFallback,
    required this.attempts,
    required this.unresolvedIssues,
    required this.rawText,
  });

  final AiGeneratedReport report;
  final bool fromLocalFallback;
  final int attempts;
  final List<String> unresolvedIssues;
  final String rawText;

  bool get isClean => unresolvedIssues.isEmpty;
}

class AiService {
  AiService({
    http.Client? client,
    ReportService? reportService,
    AiReportParser? parser,
    ReportValidator? validator,
  })  : _client = client ?? http.Client(),
        _reportService = reportService ?? ReportService(),
        _parser = parser ?? AiReportParser(),
        _validator = validator ?? ReportValidator();

  final http.Client _client;
  final ReportService _reportService;
  final AiReportParser _parser;
  final ReportValidator _validator;

  Future<List<String>> fetchModels(AiConfig config) async {
    final response = await _client.get(
      Uri.parse('https://api.chatanywhere.tech/v1/models'),
      headers: {'Authorization': 'Bearer ${config.apiKey}'},
    );
    if (response.statusCode != 200) {
      throw AiException('获取模型列表失败：HTTP ${response.statusCode}');
    }
    final decoded = _decodeJsonResponse(response);
    if (decoded is! Map || decoded['data'] is! List) {
      throw const AiException('获取模型列表失败：API 返回格式错误');
    }
    final models = <String>[];
    for (final item in decoded['data'] as List) {
      if (item is Map && item['id'] != null) {
        final id = '${item['id']}';
        final lower = id.toLowerCase();
        if ([
          'gpt',
          'claude',
          'deepseek',
          'qwen',
          'glm',
          'chat',
          'llama',
          'mistral'
        ].any((keyword) => lower.contains(keyword))) {
          models.add(id);
        }
      }
    }
    return models;
  }

  Future<void> testConnection(AiConfig config) async {
    final response = await _client.post(
      Uri.parse(config.apiUrl),
      headers: _headers(config),
      body: jsonEncode({
        'model': config.model,
        'messages': [
          {'role': 'user', 'content': '请回复：连接成功'},
        ],
        'max_tokens': 20,
      }),
    );
    if (response.statusCode != 200) {
      throw AiException(_errorMessage(response, '连接测试失败'));
    }
  }

  Future<String> suggest({
    required AiConfig config,
    required String todayContent,
    required String tomorrowContent,
    required String reportDate,
    required bool tomorrowMayBeRestDay,
    String userFeedback = '',
  }) async {
    if (config.apiKey.trim().isEmpty) {
      return _reportService
          .makeLocalSuggestion('$todayContent\n$tomorrowContent');
    }

    final restDayInstruction = tomorrowMayBeRestDay
        ? '汇报日期是 $reportDate，明天可能是周末或休息日。如果用户已确认或填写明日休息，“2、明日工作计划”只能输出“休息”，不要添加编号、括号或任何工作计划。'
        : '汇报日期是 $reportDate。';
    final feedbackInstruction = userFeedback.trim().isEmpty
        ? ''
        : '''
用户对上一版建议不满意，原因或新要求是：
${userFeedback.trim()}

重新生成时必须优先解决上述问题，但不能违反事实约束和输出格式。
''';
    final prompt = '''
你要把用户填写的工作内容整理成固定格式的中文日报。输出必须可直接粘贴到企业微信。
$feedbackInstruction

最高优先级规则：
1. 只能输出最终汇报正文，不要解释、不要前言、不要总结、不要 Markdown、不要代码块。
2. 严格保留“1、今日工作完成情况：”和“2、明日工作计划：”两个标题，标题文字不能改。
3. 只能使用用户输入中已经出现的信息；不得编造任务、模块、客户、风险、进度、数字、成果或原因。
4. 可以润色语句、合并重复项、调整顺序，但不能改变事实含义。
5. 每条任务独占一行，编号必须从 a. 开始顺序递增。
6. 不要输出“无”“暂无”“未提及”“根据内容推测”等占位解释，也不要把“无”作为编号条目（休息日除外：休息日明日计划只输出“休息”两个字，不编号、不加括号、不加省略号）。
7. 任何条目末尾严禁添加省略号“……”或“...”，也禁止添加装饰性标点收尾；条目按句意正常结束即可。
8. $restDayInstruction

处理步骤（只在心里执行，不要写出来）：
1. 先从用户输入中提取任务名、进度、当前完成简述、预计后续完成内容。
2. 今日工作按“项目性工作”模板整理：工作事项（进度，当前完成简述，预计后续完成内容）。第 3 项只有确实存在后续内容时才写。
3. 明日输入不为空时，优先按用户填写的明日输入整理明日计划。
4. 明日输入为空时，所有未完成的项目性工作都要继续存在于明日计划。未完成包括：进度低于 100%、已写预计后续、写了未完成/继续/待处理/后续/明日/下一步/推进/对接/跟进，以及今日没有写进度的任务（没写进度说明还在做）。
5. 日常性或持续性工作也要进入明日计划，例如“持续跟进中”“日常支持”“技术支持”“长期跟进”。这类工作可以不写预计进度，格式为“工作事项（预计完成的内容）”。今日出现的每一条持续性工作，明日计划里都必须有一条对应项，不能因为没写进度就漏掉。
6. 今日 100% 完成且没有明确后续或持续属性的项目性事项，严禁出现在明日计划。

今日工作格式：

1、今日工作完成情况：
a. 工作事项（进度，今天完成的工作）
b. 工作事项（进度，今天完成的工作，后续预计完成的工作）

今日工作括号规则：
- 括号内只能写“进度，今天完成的工作”或“进度，今天完成的工作，后续预计完成的工作”。
- 今日进度只能写纯百分比，例如“65%”“100%”“20%”；严禁出现“预计XX%”“预计完成XX%”等带“预计”的写法。“预计”只允许出现在明日计划。
- 如果用户原文里今日进度写成了“预计XX%”，必须去掉“预计”二字，只保留纯百分比。
- 第 3 项“后续预计完成的工作”只有在用户原文明确写了后续、待处理、继续、明日、下一步时才填写。
- 100% 完成且没有明确后续的事项，只能写两项，不要写“无”“无需跟进”“明天无”等第 3 项。

明日计划格式：

2、明日工作计划：
a. 工作事项（预计进度，预计完成的内容）
b. 工作事项（预计进度，预计完成的内容）

明日工作括号规则：
- 项目性工作括号内写“预计进度，预计完成的内容”，不要写第 3 项。
- 项目性工作的预计进度统一写“预计XX%”（例如“预计80%”“预计100%”），不要写“预计完成XX%”“预计XX%完成”等其他变体；预计进度应在今日进度基础上小幅推进，最多比今日高 15 个百分点，且最高 95%（今日 90% 时明日最多写“预计95%”，不要写成“预计100%”）。今日没有写进度的任务，明日也不要补进度。
- 日常性或持续性工作不用加进度预计，括号内只写“预计完成的内容”，例如“技术支持（持续跟进并处理临时技术问题）”。
- 不允许把“预计继续”“持续跟进中”“继续推进”写在进度位置；这些只能写在预计完成内容里。
- 如果明日输入为空，且今日工作没有未完成项目、没有后续内容、也没有日常持续类事项，“2、明日工作计划：”标题下保持空白，严禁补“无”或“暂无”作为条目。
- 如果明日休息，只输出“休息”，不要编号和括号，也不要在“休息”后加省略号。

错误示例：
- 输入“横琴省赛研课对接（70%，目前聂总已跟研课方对接，预计6月初寄出最终版道具以正式启动研课）”，今日工作保持项目性模板；明日计划应继续保留该事项，例如“横琴省赛研课对接（预计80%，继续跟进研课对接并推进最终版道具寄出准备）”。
- 今日工作进度错误写法：“威智开发计划表制作（预计65%，继续讨论开发计划）”——今日进度严禁带“预计”。正确写法：“威智开发计划表制作（65%，继续讨论开发计划）”。只有明日计划才写“预计65%”。
- 输入“威智历史项目开发对接（35%，输出会议需求的材料）”，进度低于 100%，明日计划必须继续保留该事项。
- 输入“技术支持（持续跟进中，已解决珠海、广州的问题）”，这是日常持续性工作，明日计划应保留，但不用加预计进度，例如“技术支持（持续跟进并处理临时技术问题）”。
- 输入“钉钉群答疑（100%，全天在线解答学员疑问）”，如果没有持续、日常、后续等表达，不能生成明日计划。
- 输入“课程内容检查（50%，已完成前半部分质量审核，后半部分待明日继续）”，可以生成“课程内容检查（预计65%，完成后半部分质量审核）”。
- 输入“明日工作计划为空”，不要写“建议补充：请填写明日具体工作计划。”，保持空白即可。

标准参考样例（只学习格式、详略和明日计划筛选方式，严禁复制样例中的任务到最终结果）：

1、今日工作完成情况：
a. 交付进度表进度及预计完成日期填写（100%，已完成）
b. 项目配套资料工作分配及跟踪（100%，已完成）
c. 3D航天产品说明书编写（20%，已整理好相关素材资料，明天开始正式编写）
d. 威智历史项目规则编写（10%，正在修改线上对接表的规则内容，优化不同组别的具体分值和数量，明天继续补充剩下部分并建立规则文件）
e. 电教省赛总结文件填写（100%，已完成）
f. 威智视界测试（100%，已发现两个问题并修复其中一个问题，剩下测试由亚天和剑行明天进行完整流程和潜在BUG测试）
2、明日工作计划：
a. 3D航天产品说明书编写（预计40%，开始正式编写）
b. 威智历史项目规则编写（预计30%，继续补充剩下部分并建立规则文件）

样例说明：
- 今日 100% 且无后续的事项，没有进入明日计划。
- 今日 20%、10% 这类未完成事项，进入明日计划，并把预计进度往前推进。
- 今日 100% 但明确写了剩余测试交给别人，不属于本人明日计划，不要硬塞进明日计划。
- 今日事项可以写得具体，但明日计划要更短，只写明天要继续做什么。

现在开始整理。只输出下面两个标题及对应条目。

1、今日工作完成情况：
$todayContent

2、明日工作计划：
$tomorrowContent
''';

    try {
      final response = await _client.post(
        Uri.parse(config.apiUrl),
        headers: _headers(config),
        body: jsonEncode({
          'model': config.model,
          'messages': [
            {
              'role': 'system',
              'content':
                  '你是严格的工作汇报格式化引擎。只输出用户要求的两段汇报正文，不输出解释、寒暄、Markdown 或代码块。禁止虚构事实；不确定就留空。'
            },
            {'role': 'user', 'content': prompt},
          ],
          'temperature': 0.2,
        }),
      );
      if (response.statusCode != 200) {
        return _reportService
            .makeLocalSuggestion('$todayContent\n$tomorrowContent');
      }
      final decoded = _decodeJsonResponse(response);
      final choices = decoded is Map ? decoded['choices'] : null;
      if (choices is List && choices.isNotEmpty) {
        final message = choices.first is Map ? choices.first['message'] : null;
        final content = message is Map ? message['content'] : null;
        if (content is String && content.trim().isNotEmpty) {
          return _cleanSuggestionResponse(content);
        }
      }
    } catch (_) {
      return _reportService
          .makeLocalSuggestion('$todayContent\n$tomorrowContent');
    }
    return _reportService
        .makeLocalSuggestion('$todayContent\n$tomorrowContent');
  }

  Map<String, String> _headers(AiConfig config) => {
        'Authorization': 'Bearer ${config.apiKey}',
        'Content-Type': 'application/json',
      };

  String _errorMessage(http.Response response, String fallback) {
    try {
      final decoded = _decodeJsonResponse(response);
      final error = decoded is Map ? decoded['error'] : null;
      if (error is Map && error['message'] != null) {
        return '$fallback：${error['message']}';
      }
    } catch (_) {}
    return '$fallback：HTTP ${response.statusCode}';
  }

  dynamic _decodeJsonResponse(http.Response response) {
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } catch (_) {
      return jsonDecode(response.body);
    }
  }

  String _cleanSuggestionResponse(String content) {
    var text = content.trim();
    final fence = RegExp(r'^```(?:\w+)?\s*([\s\S]*?)\s*```$');
    final fenceMatch = fence.firstMatch(text);
    if (fenceMatch != null) {
      text = fenceMatch.group(1)!.trim();
    }
    final start = text.indexOf('1、今日工作完成情况');
    if (start > 0) {
      text = text.substring(start).trim();
    }
    return text
        .replaceAll(RegExp(r'^```(?:\w+)?\s*'), '')
        .replaceAll(RegExp(r'\s*```$'), '')
        .trim();
  }

  /// 结构化生成：要求 AI 输出 JSON，本地解析 + 校验，不通过把问题回灌重试。
  /// 所有尝试失败后退化为本地整理（保证用户永远拿得到可编辑内容）。
  Future<AiGenerationOutcome> generateStructured({
    required AiConfig config,
    required String todayContent,
    required String tomorrowContent,
    required String reportDate,
    required bool tomorrowMayBeRestDay,
    String userFeedback = '',
    List<MonthlyGoal> monthlyGoals = const [],
    int maxAttempts = 3,
  }) async {
    final today = todayContent.trim();
    final tomorrow = tomorrowContent.trim();

    if (config.apiKey.trim().isEmpty) {
      return AiGenerationOutcome(
        report: ReportValidator.sanitize(_localStructured(
          today,
          tomorrow,
          tomorrowMayBeRestDay: tomorrowMayBeRestDay,
        )),
        fromLocalFallback: true,
        attempts: 0,
        unresolvedIssues: const ['未配置 API Key，已使用本地整理结果，请补充进度与细节'],
        rawText: '',
      );
    }

    var feedback = userFeedback.trim();
    var jsonMode = true;
    var attempts = 0;
    var lastRaw = '';
    var lastIssues = <ReportValidationIssue>[];

    while (attempts < maxAttempts) {
      attempts += 1;
      final prompt = _buildStructuredPrompt(
        todayContent: today,
        tomorrowContent: tomorrow,
        reportDate: reportDate,
        tomorrowMayBeRestDay: tomorrowMayBeRestDay,
        monthlyGoals: monthlyGoals,
        extraFeedback: feedback,
      );

      http.Response response;
      try {
        response = await _client.post(
          Uri.parse(config.apiUrl),
          headers: _headers(config),
          body: jsonEncode({
            'model': config.model,
            'messages': [
              {
                'role': 'system',
                'content': '你是严格的工作汇报格式化引擎。只输出一个 JSON 对象，不输出解释、寒暄、Markdown 代码块。'
                    '禁止虚构事实：只能使用用户输入里已经出现的信息。',
              },
              {'role': 'user', 'content': prompt},
            ],
            'temperature': 0.2,
            if (jsonMode) 'response_format': {'type': 'json_object'},
          }),
        );
      } catch (error) {
        lastIssues = [
          ReportValidationIssue('network', '网络请求失败（$error），请重试'),
        ];
        continue;
      }

      if (response.statusCode != 200) {
        final message = _errorMessage(response, 'AI 接口返回异常');
        // 部分兼容接口不支持 response_format，降级为纯 prompt 约束再试一次。
        if (jsonMode && _looksLikeJsonModeUnsupported(response)) {
          jsonMode = false;
          attempts -= 1;
          continue;
        }
        lastIssues = [ReportValidationIssue('http', message)];
        continue;
      }

      String content;
      try {
        final decoded = _decodeJsonResponse(response);
        final choices = decoded is Map ? decoded['choices'] : null;
        if (choices is! List || choices.isEmpty) {
          lastIssues = const [
            ReportValidationIssue('http', 'AI 返回结构缺少 choices 字段'),
          ];
          continue;
        }
        final message = choices.first is Map ? choices.first['message'] : null;
        final raw = message is Map ? message['content'] : null;
        if (raw is! String || raw.trim().isEmpty) {
          lastIssues = const [
            ReportValidationIssue('http', 'AI 返回内容为空'),
          ];
          continue;
        }
        content = raw;
        lastRaw = raw;
      } catch (error) {
        lastIssues = [
          ReportValidationIssue('http', '解析 AI 响应失败（$error）'),
        ];
        continue;
      }

      final parsed = _parser.parse(content);
      if (!parsed.isValid) {
        lastIssues = [
          ReportValidationIssue('parse', parsed.error ?? 'AI 输出无法解析'),
        ];
        feedback = lastIssues.map((issue) => '- ${issue.message}').join('\n');
        continue;
      }

      final validation = _validator.validate(
        parsed.report!,
        tomorrowMayBeRestDay: tomorrowMayBeRestDay,
        todaySourceEmpty: today.isEmpty,
        tomorrowSourceEmpty: tomorrow.isEmpty,
        todaySource: today,
      );
      if (validation.isValid) {
        return AiGenerationOutcome(
          report: ReportValidator.sanitize(parsed.report!),
          fromLocalFallback: parsed.fromTextFallback,
          attempts: attempts,
          unresolvedIssues: const [],
          rawText: lastRaw,
        );
      }

      lastIssues = validation.issues;
      feedback = validation.feedback;
    }

    final local = ReportValidator.sanitize(_localStructured(
      today,
      tomorrow,
      tomorrowMayBeRestDay: tomorrowMayBeRestDay,
    ));
    // 最终交给用户的是本地方案，遗留问题也应该针对它，
    // 而不是把已经丢弃的 AI 输出问题继续显示出来误导用户。
    final localIssues = _validator
        .validate(
          local,
          tomorrowMayBeRestDay: tomorrowMayBeRestDay,
          todaySourceEmpty: today.isEmpty,
          tomorrowSourceEmpty: tomorrow.isEmpty,
          todaySource: today,
        )
        .issues
        .map((issue) => issue.message)
        .toList();

    return AiGenerationOutcome(
      report: local,
      fromLocalFallback: true,
      attempts: attempts,
      unresolvedIssues: localIssues,
      rawText: lastRaw,
    );
  }

  bool _looksLikeJsonModeUnsupported(http.Response response) {
    if (response.statusCode != 400 && response.statusCode != 422) {
      return false;
    }
    final body = response.body.toLowerCase();
    return body.contains('response_format') || body.contains('json_object');
  }

  /// 本地整理：把用户输入按“任务名（进度，完成情况）”结构解析。
  /// 用于无 API Key 或 AI 多次生成仍不合格时的兜底。
  AiGeneratedReport _localStructured(
    String today,
    String tomorrow, {
    required bool tomorrowMayBeRestDay,
  }) {
    final todayTasks = _parser
        .parseTaskLines(today, isTomorrow: false)
        .where((task) => !ReportValidator.isPlaceholder(task.name))
        .map((task) {
      final rawProgress = task.progress.trim();
      // 用户没写百分比时（如“目前在进行本地化检查”），括号里是工作内容而不是进度；
      // 逗号前后两段都属于内容，不能只保留其中一段。
      if (!ReportValidator.todayProgressPattern.hasMatch(rawProgress)) {
        final content = _joinParts([rawProgress, task.completed]);
        return AiTaskItem(
          name: task.name,
          completed: content.isEmpty ? '进行中' : content,
          planned: task.planned,
        );
      }
      return AiTaskItem(
        name: task.name,
        progress: rawProgress,
        completed: task.completed.trim().isEmpty ? '进行中' : task.completed,
        planned: task.planned,
      );
    }).toList();

    final trimmedTomorrow = tomorrow.trim();
    final tomorrowIsRest = trimmedTomorrow == '休息' ||
        trimmedTomorrow.replaceAll(RegExp(r'[。.！!；;\s]'), '') == '休息';

    final tomorrowTasks = tomorrowIsRest
        ? <AiTaskItem>[]
        : _parser
            .parseTaskLines(trimmedTomorrow, isTomorrow: true)
            .where((task) => !ReportValidator.isPlaceholder(task.name))
            .map((task) {
            final rawProgress = task.progress.trim();
            // 用户没写百分比时，括号里写的是计划内容（如“继续推进”），不能当成进度。
            if (!ReportValidator.tomorrowProgressPattern
                    .hasMatch(rawProgress) &&
                !ReportValidator.todayProgressPattern.hasMatch(rawProgress)) {
              final content = _joinParts([rawProgress, task.completed]);
              return AiTaskItem(
                name: task.name,
                completed: content.isEmpty ? '继续推进' : content,
              );
            }
            final progress =
                rawProgress.startsWith('预计') ? rawProgress : '预计$rawProgress';
            return AiTaskItem(
              name: task.name,
              progress: progress,
              completed:
                  task.completed.trim().isEmpty ? '继续推进' : task.completed,
            );
          }).toList();

    // 今日未完成的事项必须出现在明日计划里：明日输入为空时全部顺延，
    // 用户自己写了明日计划时也要把漏掉的补上，否则持续性工作会凭空消失。
    if (!tomorrowIsRest) {
      final existing = [
        for (final task in tomorrowTasks)
          ReportValidator.normalizeName(task.name),
      ].where((name) => name.isNotEmpty).toList();
      for (final task in todayTasks) {
        final percent = ReportValidator.parsePercent(task.progress);
        // 今日没写进度的持续工作同样属于未完成，必须带到明日。
        final unfinished =
            percent == null || percent < 100 || task.planned.trim().isNotEmpty;
        if (!unfinished) {
          continue;
        }
        final key = ReportValidator.normalizeName(task.name);
        if (key.isEmpty ||
            existing.any((other) =>
                other == key || other.contains(key) || key.contains(other))) {
          continue;
        }
        existing.add(key);
        final content =
            task.planned.trim().isNotEmpty ? task.planned : task.completed;
        tomorrowTasks.add(AiTaskItem(
          name: task.name,
          completed: content.trim().isEmpty ? '继续推进' : content,
        ));
      }
    }

    return AiGeneratedReport(
      todayTasks: todayTasks,
      tomorrowTasks: tomorrowTasks,
      tomorrowIsRest: tomorrowIsRest,
    );
  }

  /// 把括号里被逗号拆开的几段内容拼回去，跳过空段与完全相同的段。
  String _joinParts(List<String> parts) {
    final kept = <String>[];
    for (final part in parts) {
      final text = part.trim();
      if (text.isEmpty || kept.contains(text)) {
        continue;
      }
      kept.add(text);
    }
    return kept.join('，');
  }

  /// 今日还没做完的事项名，用于在 prompt 里点名要求它们必须出现在明日计划。
  List<String> _unfinishedTaskNames(String todayContent) {
    final names = <String>[];
    for (final task
        in _parser.parseTaskLines(todayContent, isTomorrow: false)) {
      if (ReportValidator.isPlaceholder(task.name)) {
        continue;
      }
      final percent = ReportValidator.parsePercent(task.progress);
      final unfinished =
          percent == null || percent < 100 || task.planned.trim().isNotEmpty;
      if (unfinished && !names.contains(task.name)) {
        names.add(task.name);
      }
    }
    return names;
  }

  /// 构造 JSON 契约 prompt。格式规则与 ReportValidator 的校验规则一一对应，
  /// 避免"说的和查的不一致"。
  String _buildStructuredPrompt({
    required String todayContent,
    required String tomorrowContent,
    required String reportDate,
    required bool tomorrowMayBeRestDay,
    required List<MonthlyGoal> monthlyGoals,
    required String extraFeedback,
  }) {
    final buffer = StringBuffer();
    buffer.writeln('把用户填写的工作内容整理成结构化日报，只输出一个 JSON 对象。');
    buffer.writeln();

    if (monthlyGoals.isNotEmpty) {
      buffer.writeln('本月目标（用于对齐，不得凭空引申出新任务）：');
      for (final goal in monthlyGoals) {
        buffer.writeln('- 目标：${goal.title}');
        for (final sub in goal.subGoals) {
          final status = sub.isDone ? '（本月已完成）' : '（进行中）';
          buffer.writeln('  · 子目标：${sub.title}$status');
        }
      }
      buffer.writeln('要求：若今日工作与某子目标相关，任务名尽量沿用子目标的措辞，便于对齐；'
          '但不得为了对齐而编造未发生的进展。月度目标只是命名参考，'
          '用户原始输入里没出现的任务绝不能出现在结果中。');
      buffer.writeln();
    }

    final mustCarry = _unfinishedTaskNames(todayContent);
    if (mustCarry.isNotEmpty) {
      buffer.writeln('今日未完成、明日必须逐条出现的事项（任务名保持一致）：${mustCarry.join('、')}');
      buffer.writeln();
    }

    buffer.writeln('输出 JSON 结构（严格按此 key，不要加别的字段）：');
    buffer.writeln('''{
  "today": [
    {"name": "任务名", "progress": "65%", "completed": "今天完成的工作", "planned": "后续预计完成的工作"},
    {"name": "恒常性工作名", "progress": "", "completed": "今天做的工作"}
  ],
  "tomorrow": [
    {"name": "任务名", "progress": "预计80%", "content": "预计完成的内容"}
  ],
  "tomorrow_is_rest": false
}''');
    buffer.writeln();

    buffer.writeln('格式硬性规则（违反会被程序拒绝并要求重写）：');
    buffer.writeln('1. "today" 至少一条；每条 name 必须是真实任务名，不能是“无/暂无/未提及”等占位词。');
    buffer.writeln('2. "today" 的 progress 只有在用户原文对该事项写了百分比时才填，且必须是纯百分比，'
        '例如 "65%"、"100%"；严禁出现“预计”。'
        '用户原文没写百分比的事项（恒常性工作、日常持续性工作，如技术支持、日常答疑、持续跟进），'
        'progress 必须留空字符串 ""，严禁自行补 "0%" 或其他任何数字。');
    buffer.writeln(
        '3. "today" 的 completed 必填；planned 只在用户原文写了后续/继续/明日/下一步时才填，否则留空字符串。'
        'completed 和 planned 不能是同一句话或近义重复：用户原句只有一段描述时，只写进 completed，planned 留空。');
    buffer.writeln('4. "tomorrow" 的项目性工作 progress 写成 "预计80%" 形式，且不得低于该任务今日进度；'
        '日常持续性工作（如技术支持、持续跟进）progress 留空，content 写预计完成内容。');
    buffer.writeln('5. 今日已 100% 完成且没有后续内容的事项，不得出现在 "tomorrow" 中；'
        '只要 "today" 里存在进度低于 100%、写了 planned 或没有写进度的事项，'
        '"tomorrow" 就绝不能是空数组：这些事项必须逐条出现在 "tomorrow" 里，'
        '写明明天预计做什么，即使用户自己写了明日计划也要合并进去，不能漏。');
    buffer.writeln('6. 任何字段都不得以省略号“……”或“...”结尾，不得包含 **、#、- 等 Markdown 标记。');
    buffer.writeln('7. 条目之间不得重复；同类事项请合并，每个数组最多 15 条。');
    buffer.writeln('8. 只能使用用户输入中出现的事实，不得编造任务、客户、数字、风险或成果。');
    if (tomorrowMayBeRestDay) {
      buffer.writeln('9. 汇报日期 $reportDate，明天可能是休息日：若用户已确认休息，'
          '则 "tomorrow" 输出空数组且 "tomorrow_is_rest" 为 true。');
    } else {
      buffer.writeln('9. 汇报日期 $reportDate，"tomorrow_is_rest" 固定为 false。');
    }
    if (extraFeedback.trim().isNotEmpty) {
      buffer.writeln();
      buffer.writeln('上一版存在以下问题，这一次必须全部修正：');
      buffer.writeln(extraFeedback.trim());
    }

    buffer.writeln();
    buffer.writeln('用户今日工作原始输入：');
    buffer.writeln(todayContent.isEmpty ? '（空）' : todayContent);
    buffer.writeln();
    buffer.writeln('用户明日计划原始输入：');
    buffer.writeln(tomorrowContent.isEmpty ? '（空）' : tomorrowContent);
    buffer.writeln();
    buffer.writeln('现在只输出 JSON 对象。');
    return buffer.toString();
  }
}

class AiException implements Exception {
  const AiException(this.message);

  final String message;

  @override
  String toString() => message;
}
