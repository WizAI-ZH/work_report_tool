import 'package:flutter/material.dart';

import '../models/report_models.dart';
import '../services/goal_service.dart';

/// 月度目标管理：先在月初定「目标 + 子目标」，日报再从子目标展开，
/// 日报结构因此更稳定，也方便月底统计达成率。
class MonthlyGoalPage extends StatefulWidget {
  const MonthlyGoalPage({
    super.key,
    required this.service,
    required this.initialMonth,
  });

  final GoalService service;
  final String initialMonth;

  @override
  State<MonthlyGoalPage> createState() => _MonthlyGoalPageState();
}

class _MonthlyGoalPageState extends State<MonthlyGoalPage> {
  late String _month;
  var _goals = <MonthlyGoal>[];
  var _loading = true;
  var _changed = false;

  @override
  void initState() {
    super.initState();
    _month = widget.initialMonth;
    _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() => _loading = true);
    }
    final goals = await widget.service.loadForMonth(_month);
    if (!mounted) {
      return;
    }
    setState(() {
      _goals = goals;
      _loading = false;
    });
  }

  void _shiftMonth(int delta) {
    final base = DateTime.tryParse('$_month-01');
    if (base == null) {
      return;
    }
    final next = DateTime(base.year, base.month + delta, 1);
    setState(() => _month = GoalService.monthKey(next));
    _load();
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _createGoal() async {
    final goal = await showDialog<MonthlyGoal>(
      context: context,
      builder: (context) => _GoalEditorDialog(month: _month),
    );
    if (goal == null) {
      return;
    }
    await widget.service.upsert(goal);
    _changed = true;
    await _load();
    _snack('月度目标已保存');
  }

  Future<void> _editGoal(MonthlyGoal goal) async {
    final updated = await showDialog<MonthlyGoal>(
      context: context,
      builder: (context) =>
          _GoalEditorDialog(month: _month, initial: goal),
    );
    if (updated == null) {
      return;
    }
    await widget.service.upsert(updated);
    _changed = true;
    await _load();
  }

  Future<void> _deleteGoal(MonthlyGoal goal) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除目标'),
        content: Text('确定删除“${goal.title}”及其全部子目标吗？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('删除')),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    await widget.service.remove(goal.id);
    _changed = true;
    await _load();
  }

  Future<void> _addSubGoal(MonthlyGoal goal) async {
    final controller = TextEditingController();
    final title = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('为“${goal.title}”添加子目标'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
              labelText: '子目标', border: OutlineInputBorder()),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('添加')),
        ],
      ),
    );
    controller.dispose();
    final value = title?.trim() ?? '';
    if (value.isEmpty) {
      return;
    }
    await widget.service.upsert(goal.copyWith(subGoals: [
      ...goal.subGoals,
      MonthlySubGoal(id: GoalService.newId('sub'), title: value),
    ]));
    _changed = true;
    await _load();
  }

  Future<void> _editSubGoal(MonthlyGoal goal, MonthlySubGoal sub) async {
    final result = await showDialog<MonthlySubGoal>(
      context: context,
      builder: (context) => _SubGoalEditorDialog(sub: sub),
    );
    if (result == null) {
      return;
    }
    await widget.service.updateSubGoal(
      goal.id,
      sub.id,
      title: result.title,
      progress: result.progress,
      status: result.status,
      note: result.note,
    );
    _changed = true;
    await _load();
  }

  Future<void> _toggleSubGoal(MonthlyGoal goal, MonthlySubGoal sub) async {
    await widget.service.updateSubGoal(
      goal.id,
      sub.id,
      status: sub.isDone ? 'active' : 'done',
      progress: sub.isDone ? sub.progress : '100%',
    );
    _changed = true;
    await _load();
  }

  Future<void> _deleteSubGoal(MonthlyGoal goal, MonthlySubGoal sub) async {
    await widget.service.upsert(goal.copyWith(
      subGoals: goal.subGoals.where((item) => item.id != sub.id).toList(),
    ));
    _changed = true;
    await _load();
  }

  Future<void> _rollOver() async {
    final count = await widget.service.rollOverFromPreviousMonth(_month);
    if (count > 0) {
      _changed = true;
      await _load();
      _snack('已从上一月延续 $count 个未完成子目标');
    } else {
      _snack('上一月没有可延续的未完成子目标');
    }
  }

  @override
  Widget build(BuildContext context) {
    final subGoals = _goals.expand((goal) => goal.subGoals).toList();
    final doneCount = subGoals.where((sub) => sub.isDone).length;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          Navigator.pop(context, _changed);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('月度目标'),
          leading: IconButton(
            tooltip: '返回',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.pop(context, _changed),
          ),
          actions: [
            TextButton.icon(
              onPressed: _rollOver,
              icon: const Icon(Icons.move_down),
              label: const Text('延续上月未完成'),
            ),
            const SizedBox(width: 8),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _createGoal,
          icon: const Icon(Icons.add),
          label: const Text('新建目标'),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                children: [
                  _monthBar(),
                  const SizedBox(height: 12),
                  if (subGoals.isNotEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('本月完成度',
                                style: Theme.of(context).textTheme.titleSmall),
                            const SizedBox(height: 8),
                            LinearProgressIndicator(
                              value: subGoals.isEmpty
                                  ? 0
                                  : doneCount / subGoals.length,
                              minHeight: 8,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            const SizedBox(height: 6),
                            Text('$doneCount / ${subGoals.length} 个子目标已完成'),
                          ],
                        ),
                      ),
                    ),
                  if (_goals.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 48),
                      child: Column(
                        children: [
                          const Icon(Icons.flag_outlined,
                              size: 48, color: Colors.grey),
                          const SizedBox(height: 12),
                          Text('$_month 还没有月度目标',
                              style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 6),
                          const Text(
                            '先定目标，日报就能直接从子目标展开，结构更清楚。',
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  for (final goal in _goals) ...[
                    _goalCard(goal),
                    const SizedBox(height: 12),
                  ],
                ],
              ),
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

  Widget _goalCard(MonthlyGoal goal) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    goal.title,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Text('${goal.doneCount}/${goal.subGoalCount}'),
                PopupMenuButton<String>(
                  tooltip: '更多',
                  onSelected: (value) {
                    switch (value) {
                      case 'edit':
                        _editGoal(goal);
                      case 'delete':
                        _deleteGoal(goal);
                    }
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'edit', child: Text('编辑目标')),
                    PopupMenuItem(value: 'delete', child: Text('删除目标')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (final sub in goal.subGoals)
              CheckboxListTile(
                value: sub.isDone,
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: (_) => _toggleSubGoal(goal, sub),
                title: Text(
                  sub.title,
                  style: TextStyle(
                    decoration: sub.isDone ? TextDecoration.lineThrough : null,
                    color: sub.isDone ? Colors.grey : null,
                  ),
                ),
                subtitle: sub.note.trim().isEmpty && sub.progress.trim().isEmpty
                    ? null
                    : Text([
                        if (sub.progress.trim().isNotEmpty) sub.progress.trim(),
                        if (sub.note.trim().isNotEmpty) sub.note.trim(),
                      ].join(' · ')),
                secondary: PopupMenuButton<String>(
                  tooltip: '子目标操作',
                  onSelected: (value) {
                    switch (value) {
                      case 'edit':
                        _editSubGoal(goal, sub);
                      case 'delete':
                        _deleteSubGoal(goal, sub);
                    }
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'edit', child: Text('编辑子目标')),
                    PopupMenuItem(value: 'delete', child: Text('删除子目标')),
                  ],
                ),
              ),
            if (goal.subGoals.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('还没有子目标，点击下方“添加子目标”。'),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _addSubGoal(goal),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('添加子目标'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GoalEditorDialog extends StatefulWidget {
  const _GoalEditorDialog({required this.month, this.initial});

  final String month;
  final MonthlyGoal? initial;

  @override
  State<_GoalEditorDialog> createState() => _GoalEditorDialogState();
}

class _GoalEditorDialogState extends State<_GoalEditorDialog> {
  late final TextEditingController _title;
  late final TextEditingController _subGoals;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.initial?.title ?? '');
    _subGoals = TextEditingController(
        text: widget.initial?.subGoals.map((sub) => sub.title).join('\n') ?? '');
  }

  @override
  void dispose() {
    _title.dispose();
    _subGoals.dispose();
    super.dispose();
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) {
      return;
    }
    final existing = widget.initial?.subGoals ?? const <MonthlySubGoal>[];
    final lines = _subGoals.text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    final subGoals = <MonthlySubGoal>[];
    for (final line in lines) {
      MonthlySubGoal? existingSub;
      for (final sub in existing) {
        if (sub.title.trim() == line) {
          existingSub = sub;
          break;
        }
      }
      subGoals.add(existingSub ??
          MonthlySubGoal(id: GoalService.newId('sub'), title: line));
    }
    Navigator.pop(
      context,
      MonthlyGoal(
        id: widget.initial?.id ?? GoalService.newId('goal'),
        month: widget.month,
        title: title,
        subGoals: subGoals,
        createdAt: widget.initial?.createdAt ??
            DateTime.now().toString().substring(0, 19),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.initial == null ? '新建月度目标' : '编辑月度目标'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _title,
                autofocus: true,
                decoration: const InputDecoration(
                    labelText: '目标', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _subGoals,
                minLines: 4,
                maxLines: 10,
                decoration: const InputDecoration(
                  labelText: '子目标（每行一个）',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

class _SubGoalEditorDialog extends StatefulWidget {
  const _SubGoalEditorDialog({required this.sub});

  final MonthlySubGoal sub;

  @override
  State<_SubGoalEditorDialog> createState() => _SubGoalEditorDialogState();
}

class _SubGoalEditorDialogState extends State<_SubGoalEditorDialog> {
  late final TextEditingController _title;
  late final TextEditingController _progress;
  late final TextEditingController _note;
  late bool _done;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.sub.title);
    _progress = TextEditingController(text: widget.sub.progress);
    _note = TextEditingController(text: widget.sub.note);
    _done = widget.sub.isDone;
  }

  @override
  void dispose() {
    _title.dispose();
    _progress.dispose();
    _note.dispose();
    super.dispose();
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) {
      return;
    }
    Navigator.pop(
      context,
      MonthlySubGoal(
        id: widget.sub.id,
        title: title,
        progress: _progress.text.trim(),
        status: _done ? 'done' : 'active',
        note: _note.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑子目标'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _title,
                decoration: const InputDecoration(
                    labelText: '子目标', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _progress,
                decoration: const InputDecoration(
                    labelText: '进度',
                    hintText: '例如 65%（可留空）',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _note,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                    labelText: '备注（可留空）',
                    border: OutlineInputBorder()),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('标记为已完成'),
                value: _done,
                onChanged: (value) => setState(() => _done = value),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}
