/// 查找替换栏组件。
///
/// 提供查找、替换、上一个/下一个、替换/全部替换功能。
///
/// 实际的匹配搜索与高亮由 re_editor 的 [CodeFindController] 完成
/// （隔离 isolate 执行，超大文件不阻塞 UI），本组件只负责输入 UI：
/// 关键字/替换文本写入查找控制器，计数与导航读取其结果。
library widgets.find_replace_bar;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:re_editor/re_editor.dart';

import '../providers/editor_provider.dart';
import '../providers/file_list_provider.dart';

/// 查找替换栏。
class FindReplaceBar extends StatefulWidget {
  const FindReplaceBar({super.key});

  @override
  State<FindReplaceBar> createState() => _FindReplaceBarState();
}

class _FindReplaceBarState extends State<FindReplaceBar> {
  late TextEditingController _findInputController;
  late TextEditingController _replaceInputController;
  late FocusNode _findFocusNode;

  /// 无活动文件时的占位通知器（保持监听结构稳定）。
  late final ValueNotifier<CodeFindValue?> _noFindNotifier =
      ValueNotifier<CodeFindValue?>(null);

  @override
  void initState() {
    super.initState();
    final editor = context.read<EditorProvider>();
    _findInputController = TextEditingController(text: editor.findText);
    _replaceInputController = TextEditingController(text: editor.replaceText);
    _findFocusNode = FocusNode();
    // 自动聚焦查找框
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _findFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _findInputController.dispose();
    _replaceInputController.dispose();
    _findFocusNode.dispose();
    _noFindNotifier.dispose();
    super.dispose();
  }

  /// 当前查找控制器（无活动文件时回退到占位通知器）。
  Listenable get _findListenable =>
      context.read<EditorProvider>().findController ?? _noFindNotifier;

  @override
  Widget build(BuildContext context) {
    final editor = context.watch<EditorProvider>();
    final isReadOnly =
        context.watch<FileListProvider>().activeFile?.isReadOnly ?? false;
    // 同步控制器文本（程序化预填：全局搜索跳转、选中文本预填）
    if (_findInputController.text != editor.findText) {
      _findInputController.text = editor.findText;
    }
    if (_replaceInputController.text != editor.replaceText) {
      _replaceInputController.text = editor.replaceText;
    }

    final isRegexError = editor.useRegex && editor.findError != null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).dividerColor,
            width: 1,
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 查找行
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 32,
                  child: TextField(
                    controller: _findInputController,
                    focusNode: _findFocusNode,
                    decoration: const InputDecoration(
                      hintText: '查找',
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      border: OutlineInputBorder(),
                    ),
                    onChanged: editor.setFindText,
                    onSubmitted: (_) => editor.findNext(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // 正则开关
              IconButton(
                icon: const Text(
                  '.*',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'monospace',
                  ),
                ),
                tooltip: '使用正则表达式',
                constraints: const BoxConstraints(
                  minWidth: 28,
                  minHeight: 28,
                ),
                padding: EdgeInsets.zero,
                style: editor.useRegex
                    ? IconButton.styleFrom(
                        backgroundColor:
                            Theme.of(context).colorScheme.primaryContainer,
                      )
                    : null,
                onPressed: () => editor.setUseRegex(!editor.useRegex),
              ),
              const SizedBox(width: 4),
              // 匹配计数：来自查找控制器的搜索结果
              ListenableBuilder(
                listenable: _findListenable,
                builder: (context, _) {
                  final value = editor.findController?.value;
                  final result = value?.result;
                  final matchCount = result?.matches.length ?? 0;
                  final currentIndex = result?.index ?? 0;
                  final matchText = isRegexError
                      ? '正则错误'
                      : (value?.searching ?? false
                          ? '搜索中…'
                          : (matchCount > 0
                              ? '${currentIndex + 1}/$matchCount'
                              : (editor.findText.isNotEmpty ? '无匹配' : '')));
                  return Text(
                    matchText,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: isRegexError
                              ? Theme.of(context).colorScheme.error
                              : null,
                        ),
                  );
                },
              ),
              ListenableBuilder(
                listenable: _findListenable,
                builder: (context, _) {
                  final hasMatches = _hasMatches(editor);
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.keyboard_arrow_up, size: 20),
                        tooltip: '上一个匹配',
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed:
                            hasMatches ? editor.findPrevious : null,
                      ),
                      IconButton(
                        icon: const Icon(Icons.keyboard_arrow_down, size: 20),
                        tooltip: '下一个匹配',
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: hasMatches ? editor.findNext : null,
                      ),
                    ],
                  );
                },
              ),
              IconButton(
                icon: const Icon(Icons.close, size: 18),
                tooltip: '关闭',
                constraints: const BoxConstraints(
                  minWidth: 28,
                  minHeight: 28,
                ),
                padding: EdgeInsets.zero,
                onPressed: () => editor.hideFindReplace(),
              ),
            ],
          ),
          const SizedBox(height: 4),
          // 替换行
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 32,
                  child: TextField(
                    controller: _replaceInputController,
                    decoration: const InputDecoration(
                      hintText: '替换',
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      border: OutlineInputBorder(),
                    ),
                    onChanged: editor.setReplaceText,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ListenableBuilder(
                listenable: _findListenable,
                builder: (context, _) {
                  final hasMatches = _hasMatches(editor);
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: hasMatches && !isReadOnly
                            ? editor.replaceMatch
                            : null,
                        child: const Text('替换'),
                      ),
                      TextButton(
                        onPressed: hasMatches && !isReadOnly
                            ? editor.replaceAllMatches
                            : null,
                        child: const Text('全部替换'),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 查找控制器是否已有可用匹配结果（未过期且非空）。
  bool _hasMatches(EditorProvider editor) {
    final value = editor.findController?.value;
    if (value == null || value.searching) return false;
    final result = value.result;
    if (result == null) return false;
    return result.matches.isNotEmpty && !result.dirty;
  }
}
