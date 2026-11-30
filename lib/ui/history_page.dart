import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/report_models.dart';
import '../services/export_service.dart';
import '../services/goal_service.dart';
import '../services/summary_service.dart';

/// 历史检索 + 月度统计 + 导出。
/// 汇报数据本来就在本地，这里把它聚合成可检索、可量化、可交付的视图。
class HistoryPage extends StatefulWidget {
  const HistoryPage({
    super.key,
    required this.summary,
    required this.goals,
    required this.exportService,
    required this.initialMonth,
    required this.keywordSeed,
  });

  final SummaryService summary;
  final GoalService goals;
  final ExportService exportService;
  final String initialMonth;

  /// 从主界面带入的关键词（例如当前姓名），便于只统计自己的记录。
  final String keywordSeed;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  var _entries = <HistoryEntry>[];
  final _monthly = <String, MonthlySummary>{};
  var _goals = <MonthlyGoal>[];
  var _loading = true;
  var _exporting = false;
  late String _month;
  late final TextEditingController _keyword;
  var _filtered = <HistoryEntry>[];

  @override
  void initState() {
    super.initState();
    _month = widget.initialMonth;
    _keyword = TextEditingController(text: widget.keywordSeed);
    _load();
  }

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final entries = await widget.summary.loadAll();
    if (!mounted) {
      return;
    }
    setState(() {
      _entries = entries;
      _filtered = _applyFilter(entries);
      _loading = false;
    });
    await _loadMonth();
  }

  Future<void> _loadMonth() async {
    final goals = await widget.goals.loadForMonth(_month);
    final summary = await widget.summary.monthlySummary(
      _month,
      goals: goals,
      preloaded: _entries,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _goals = goals;
      _monthly[_month] = summary;
    });
  }

  List<HistoryEntry> _applyFilter(List<HistoryEntry> entries) {
    return widget.summary.search(entries, keyword: _keyword.text);
  }

  List<HistoryEntry> get _monthEntries =>
      _entries.where((entry) => entry.record.date.startsWith(_month)).toList();

  MonthlySummary get _summary {
    return _monthly[_month] ??
        const MonthlySummary(
          month: '',
          reportDays: 0,
          currentStreak: 0,
          totalTasks: 0,
          completedTasks: 0,
          dailyCounts: [],
          goalSubGoalCount: 0,
          goalDoneCount: 0,
        );
  }

  void _shiftMonth(int delta) {
    final base = DateTime.tryParse('$_month-01');
    if (base == null) {
      return;
    }
    final next = DateTime(base.year, base.month + delta, 1);
    setState(() => _month = GoalService.monthKey(next));
    _loadMonth();
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _export({required bool csv}) async {
    if (_monthEntries.isEmpty) {
      _snack('本月还没有可导出的汇报');
      return;
    }
    setState(() => _exporting = true);
    try {
      final path = csv
          ? await widget.exportService.exportCsv(
              month: _month,
              entries: _monthEntries,
            )
          : await widget.exportService.exportMarkdown(
              month: _month,
              entries: _monthEntries,
              goals: _goals,
            );
      _snack('已导出：$path');
    } catch (error) {
      _snack('导出失败：$error');
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  Future<void> _openEntry(HistoryEntry entry) async {
    final apply = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${entry.record.date}　${entry.record.user}'),
        content: SizedBox(
          width: 640,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 480),
            child: SingleChildScrollView(
              child: SelectableText(entry.record.report),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(
                  ClipboardData(text: entry.record.report));
              if (context.mounted) {
                Navigator.pop(context, false);
              }
            },
            child: const Text('复制内容'),
          ),
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('关闭')),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('应用到当前编辑'),
          ),
        ],
      ),
    );
    if (apply == true && mounted) {
      Navigator.pop(context, entry.record);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('历史与统计'),
        actions: [
          TextButton.icon(
            onPressed: _exporting ? null : () => _export(csv: false),
            icon: const Icon(Icons.description_outlined),
            label: const Text('导出 Markdown'),
          ),
          TextButton.icon(
            onPressed: _exporting ? null : () => _export(csv: true),
            icon: const Icon(Icons.table_chart_outlined),
            label: const Text('导出 CSV'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _monthBar(),
                const SizedBox(height: 8),
                _stats(),
                const SizedBox(height: 16),
                _dailyChart(),
                const SizedBox(height: 16),
                TextField(
                  controller: _keyword,
                  onChanged: (value) => setState(
                      () => _filtered = _applyFilter(_entries)),
                  decoration: InputDecoration(
                    labelText: '搜索历史（关键词/姓名/部门/内容）',
                    prefixIcon: const Icon(Icons.search),
                    border: const OutlineInputBorder(),
                    suffixIcon: _keyword.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空',
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _keyword.clear();
                              setState(() =>
                                  _filtered = _applyFilter(_entries));
                            },
                          ),
                  ),
                ),
                const SizedBox(height: 12),
                if (_filtered.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 48),
                    child: Center(child: Text('没有匹配的历史记录')),
                  ),
                for (final entry in _filtered)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: const Icon(Icons.history),
                      title: Text(
                          '${entry.record.date}　${entry.record.user}　${entry.record.department}'),
                      subtitle: Text(
                        entry.record.report
                            .replaceAll(RegExp(r'\s+'), ' ')
                            .trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => _openEntry(entry),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _monthBar() {
    return Row(
      children: [
        IconButton(
          tooltip: '上一个月',
          onPressed: () => _shiftMonth(-1),
          icon: const Icon(Icons.chevron_left),
        ),
        Expanded(
          child: Text(
            _month,
            textAlign: TextAlign.center,
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
        IconButton(
          tooltip: '下一个月',
          onPressed: () => _shiftMonth(1),
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }

  Widget _stats() {
    final summary = _summary;
    final taskRate = (summary.taskCompletionRate * 100).toStringAsFixed(0);
    final goalRate = (summary.goalCompletionRate * 100).toStringAsFixed(0);
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        _statCard('汇报天数', '${summary.reportDays} 天', Icons.event_available),
        _statCard('连续汇报', '${summary.currentStreak} 天', Icons.local_fire_department),
        _statCard('任务完成率', '$taskRate%',
            Icons.check_circle_outline),
        _statCard('目标达成率', '$goalRate%', Icons.flag_outlined),
      ],
    );
  }

  Widget _statCard(String label, String value, IconData icon) {
    return Container(
      width: 170,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(fontSize: 12)),
            ],
          ),
          const SizedBox(height: 6),
          Text(value,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _dailyChart() {
    final counts = _summary.dailyCounts;
    if (counts.isEmpty) {
      return const SizedBox.shrink();
    }
    final maxCount =
        counts.fold<int>(1, (previous, value) => value > previous ? value : previous);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('每日汇报分布', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        SizedBox(
          height: 72,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < counts.length; i++)
                Expanded(
                  child: Tooltip(
                    message: '${i + 1} 日：${counts[i]} 条',
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      height: counts[i] == 0
                          ? 2
                          : 8 + 56 * (counts[i] / maxCount),
                      decoration: BoxDecoration(
                        color: counts[i] == 0
                            ? Theme.of(context).dividerColor
                            : Theme.of(context).colorScheme.primary,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
