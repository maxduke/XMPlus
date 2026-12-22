import 'package:flutter/material.dart';

import '../../services/app_log.dart';
import 'adaptive_text.dart';
import 'app_icon.dart';

Future<int?> showPageJumpDialog(
  BuildContext context, {
  required int page,
  required int total,
  required int pageSize,
}) async {
  AppLog.instance.trace(
    'lib/common/widgets/content_paging.dart::showPageJumpDialog',
  );

  final last = (total / pageSize).ceil().clamp(1, 10000);
  final form = GlobalKey<FormState>();
  var selected = page;
  return showDialog<int>(
    context: context,
    builder: (context) {
      AppLog.instance.trace(
        'lib/common/widgets/content_paging.dart::showPageJumpDialog.closure#1',
      );

      void submit() {
        AppLog.instance.trace(
          'lib/common/widgets/content_paging.dart::showPageJumpDialog.closure#1.submit',
        );

        if (!form.currentState!.validate()) return;
        form.currentState!.save();
        Navigator.of(context).pop(selected);
      }

      void selectPage(int value) {
        AppLog.instance.trace(
          'lib/common/widgets/content_paging.dart::showPageJumpDialog.closure#1.selectPage',
        );

        Navigator.of(context).pop(value);
      }

      return AlertDialog(
        title: const Text('跳转页码'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Form(
              key: form,
              child: TextFormField(
                initialValue: '$page',
                autofocus: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: '页码',
                  helperText: '请输入 1–$last 页',
                ),
                validator: (value) {
                  AppLog.instance.trace(
                    'lib/common/widgets/content_paging.dart::showPageJumpDialog.closure#1.closure#1',
                  );

                  if (value == null || !RegExp(r'^[0-9]+$').hasMatch(value))
                    return '请输入数字页码';
                  final number = int.tryParse(value);
                  if (number == null || number < 1 || number > last)
                    return '页码须在 1–$last 之间';
                  return null;
                },
                onSaved: (value) {
                  AppLog.instance.trace(
                    'lib/common/widgets/content_paging.dart::showPageJumpDialog.closure#1.closure#2',
                  );
                  selected = int.parse(value!);
                },
                onFieldSubmitted: (_) {
                  AppLog.instance.trace(
                    'lib/common/widgets/content_paging.dart::showPageJumpDialog.closure#1.closure#3',
                  );
                  submit();
                },
              ),
            ),
            if (last > 1) ...[
              const SizedBox(height: 12),
              _PageSegmentChips(
                currentPage: page,
                lastPage: last,
                pageSize: pageSize,
                total: total,
                onSelectPage: selectPage,
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              AppLog.instance.trace(
                'lib/common/widgets/content_paging.dart::showPageJumpDialog.closure#1.closure#4',
              );
              Navigator.of(context).pop();
            },
            child: const Text('取消'),
          ),
          FilledButton(onPressed: submit, child: const Text('跳转')),
        ],
      );
    },
  );
}

class ContentPaging extends StatelessWidget {
  const ContentPaging({
    required this.page,
    required this.total,
    required this.pageSize,
    required this.busy,
    required this.onPage,
    super.key,
  });
  final int page, total, pageSize;
  final bool busy;
  final Future<void> Function(int) onPage;

  Future<void> _jumpToPage(BuildContext context) async {
    AppLog.instance.trace(
      'lib/common/widgets/content_paging.dart::ContentPaging._jumpToPage',
    );
    final target = await showPageJumpDialog(
      context,
      page: page,
      total: total,
      pageSize: pageSize,
    );
    if (target != null && context.mounted && !busy) await onPage(target);
  }

  @override
  Widget build(BuildContext context) {
    AppLog.instance.trace(
      'lib/common/widgets/content_paging.dart::ContentPaging.build',
    );
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          IconButton(
            tooltip: '上一页',
            onPressed: busy || page <= 1
                ? null
                : () {
                    AppLog.instance.trace(
                      'lib/common/widgets/content_paging.dart::ContentPaging.build.closure#1',
                    );
                    onPage(page - 1);
                  },
            icon: const AppIcon(Icons.chevron_left),
          ),
          Expanded(
            child: TextButton(
              onPressed: busy
                  ? null
                  : () {
                      AppLog.instance.trace(
                        'lib/common/widgets/content_paging.dart::ContentPaging.build.closure#2',
                      );
                      _jumpToPage(context);
                    },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AdaptiveText(
                    '第 $page / ${(total / pageSize).ceil().clamp(1, 10000)} 页',
                  ),
                  AdaptiveText(
                    '共 $total 项',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: '下一页',
            onPressed: busy || page * pageSize >= total
                ? null
                : () {
                    AppLog.instance.trace(
                      'lib/common/widgets/content_paging.dart::ContentPaging.build.closure#3',
                    );
                    onPage(page + 1);
                  },
            icon: const AppIcon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }
}

class _PageSegmentChips extends StatelessWidget {
  const _PageSegmentChips({
    required this.currentPage,
    required this.lastPage,
    required this.pageSize,
    required this.total,
    required this.onSelectPage,
  });

  final int currentPage;
  final int lastPage;
  final int pageSize;
  final int total;
  final ValueChanged<int> onSelectPage;

  @override
  Widget build(BuildContext context) {
    AppLog.instance.trace(
      'lib/common/widgets/content_paging.dart::_PageSegmentChips.build',
    );
    var pagesPerGroup = 1;
    if (lastPage > 10) {
      pagesPerGroup = (100 / pageSize).round().clamp(1, 20);
      while ((lastPage / pagesPerGroup).ceil() > 30) {
        pagesPerGroup += 1;
      }
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 180),
      child: SingleChildScrollView(
        child: Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (
              var startPage = 1;
              startPage <= lastPage;
              startPage += pagesPerGroup
            )
              () {
                AppLog.instance.trace(
                  'lib/common/widgets/content_paging.dart::_PageSegmentChips.build.closure#1',
                );
                final endPage = (startPage + pagesPerGroup - 1).clamp(
                  startPage,
                  lastPage,
                );
                final startItem = (startPage - 1) * pageSize + 1;
                final endItem = (endPage * pageSize).clamp(startItem, total);
                final selected =
                    currentPage >= startPage && currentPage <= endPage;
                return ChoiceChip(
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  label: Text('$startItem–$endItem'),
                  selected: selected,
                  onSelected: (_) {
                    AppLog.instance.trace(
                      'lib/common/widgets/content_paging.dart::_PageSegmentChips.build.closure#1.closure#1',
                    );
                    onSelectPage(startPage);
                  },
                );
              }(),
          ],
        ),
      ),
    );
  }
}
