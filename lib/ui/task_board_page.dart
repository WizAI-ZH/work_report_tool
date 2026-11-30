import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/report_models.dart';
import '../services/storage_service.dart';

/// 任务看板：把日报里解析出的任务按「待开始 / 进行中 / 已完成」三列展示，
/// 跨天跟踪同一个任务的进度，避免每天都在重复填写同样的内容。
class TaskBoardPage extends StatefulWidget {
  const TaskBoardPage({super.key, required this.storage});

  final StorageService storage;

  @override
  State<TaskBoardPage> createState() => _TaskBoardPageState();
}

class _TaskBoardPageState extends State<TaskBoardPage> {
  var _tasks = <TaskItem>[];
  var _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final tasks = await widget.storage.loadTasks();
    if (!mounted) {
      return;
    }
    setState(() {
      _tasks = tasks;
      _loading = false;
    });
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  TaskItem _withStatus(TaskItem task, String status) {
    return TaskItem(
      id: task.id,
      name: task.name,
      progress: task.progress,
      completed: task.completed,
      planned: task.planned,
      createdAt: task.createdAt,
      status: status,
    );
  }

  Future<void> _move(TaskItem task, String status) async {
    await widget.storage.upsertTask(_withStatus(task, status));
    await _load();
  }

  Future<void> _delete(TaskItem task) async {
    await widget.storage.deleteTask(task.id);
    await _load();
    _snack('已删除“${task.name}”');
  }

  Future<void> _create() async {
    final task = await showDialog<TaskItem>(
      context: context,
      builder: (context) => const _TaskEditorDialog(),
    );
    if (task == null) {
      return;
    }
    await widget.storage.upsertTask(task);
    await _load();
  }

  Future<void> _edit(TaskItem task) async {
    final updated = await showDialog<TaskItem>(
      context: context,
      builder: (context) => _TaskEditorDialog(initial: task),
    );
    if (updated == null) {
      return;
    }
    await widget.storage.upsertTask(updated);
    await _load();
  }

  static String _statusLabel(String status) {
    switch (status) {
      case 'done':
        return '已完成';
      case 'todo':
        return '待开始';
      default:
        return '进行中';
    }
  }

  @override
  Widget build(BuildContext context) {
    final columns = <String, List<TaskItem>>{
      'todo': _tasks.where((task) => task.status == 'todo').toList(),
      'in_progress':
          _tasks.where((task) => task.status == 'in_progress').toList(),
      'done': _tasks.where((task) => task.status == 'done').toList(),
    };
    return Scaffold(
      appBar: AppBar(
        title: const Text('任务看板'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _create,
        icon: const Icon(Icons.add),
        label: const Text('新建任务'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _tasks.isEmpty
              ? const Center(child: Text('还没有任务。生成一次汇报后会自动收集任务，也可以手动新建。'))
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final entry in columns.entries) ...[
                        _column(entry.key, entry.value),
                        const SizedBox(width: 12),
                      ],
                    ],
                  ),
                ),
    );
  }

  Widget _column(String status, List<TaskItem> tasks) {
    final width = MediaQuery.sizeOf(context).width < 700 ? 280.0 : 340.0;
    return Container(
      width: width,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Text(
              '${_statusLabel(status)}（${tasks.length}）',
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
          if (tasks.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('暂无任务'),
            ),
          for (final task in tasks) _card(task),
        ],
      ),
    );
  }

  Widget _card(TaskItem task) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    task.name,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      decoration: task.status == 'done'
                          ? TextDecoration.lineThrough
                          : null,
                      color: task.status == 'done' ? Colors.grey : null,
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: '更多',
                  onSelected: (value) {
                    switch (value) {
                      case 'todo':
                        _move(task, 'todo');
                      case 'in_progress':
                        _move(task, 'in_progress');
                      case 'done':
                        _move(task, 'done');
                      case 'edit':
                        _edit(task);
                      case 'delete':
                        _delete(task);
                    }
                  },
                  itemBuilder: (context) => [
                    if (task.status != 'todo')
                      const PopupMenuItem(value: 'todo', child: Text('移到待开始')),
                    if (task.status != 'in_progress')
                      const PopupMenuItem(
                          value: 'in_progress', child: Text('移到进行中')),
                    if (task.status != 'done')
                      const PopupMenuItem(value: 'done', child: Text('移到已完成')),
                    const PopupMenuItem(value: 'edit', child: Text('编辑')),
                    const PopupMenuItem(value: 'delete', child: Text('删除')),
                  ],
                ),
              ],
            ),
            if (task.progress.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(task.progress, style: const TextStyle(fontSize: 12)),
                ),
              ),
            if (task.completed.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(task.completed,
                    style: TextStyle(fontSize: 12, color: Colors.grey[700])),
              ),
            if (task.planned.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text('下一步：${task.planned}',
                    style: TextStyle(fontSize: 12, color: Colors.grey[700])),
              ),
          ],
        ),
      ),
    );
  }
}

class _TaskEditorDialog extends StatefulWidget {
  const _TaskEditorDialog({this.initial});

  final TaskItem? initial;

  @override
  State<_TaskEditorDialog> createState() => _TaskEditorDialogState();
}

class _TaskEditorDialogState extends State<_TaskEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _progress;
  late final TextEditingController _completed;
  late final TextEditingController _planned;
  late String _status;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.initial?.name ?? '');
    _progress = TextEditingController(text: widget.initial?.progress ?? '');
    _completed = TextEditingController(text: widget.initial?.completed ?? '');
    _planned = TextEditingController(text: widget.initial?.planned ?? '');
    _status = widget.initial?.status ?? 'todo';
  }

  @override
  void dispose() {
    _name.dispose();
    _progress.dispose();
    _completed.dispose();
    _planned.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      return;
    }
    Navigator.pop(
      context,
      TaskItem(
        id: widget.initial?.id ?? 'task_${DateTime.now().microsecondsSinceEpoch}',
        name: name,
        progress: _progress.text.trim(),
        completed: _completed.text.trim(),
        planned: _planned.text.trim(),
        createdAt: widget.initial?.createdAt ??
            DateFormat('yyyy-MM-dd').format(DateTime.now()),
        status: _status,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.initial == null ? '新建任务' : '编辑任务'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(
                    labelText: '任务名', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _progress,
                decoration: const InputDecoration(
                    labelText: '进度',
                    hintText: '例如 65%',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _completed,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                    labelText: '当前进展',
                    alignLabelWithHint: true,
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _planned,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                    labelText: '下一步计划',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _status,
                decoration: const InputDecoration(
                    labelText: '状态', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'todo', child: Text('待开始')),
                  DropdownMenuItem(value: 'in_progress', child: Text('进行中')),
                  DropdownMenuItem(value: 'done', child: Text('已完成')),
                ],
                onChanged: (value) =>
                    setState(() => _status = value ?? 'todo'),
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
