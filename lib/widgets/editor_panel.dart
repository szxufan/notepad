/// 右侧编辑区域组件。
///
/// 使用 re_editor 的 [CodeEditor] 实现虚拟化渲染：只排版可见行，
/// 超大文件（数十万行/数百万字）下输入与回车保持流畅。
/// 支持等宽字体、Ctrl+滚轮调节字体大小，
/// 右键菜单提供 AI 摘要/润色/翻译选中文本。
///
/// 内容同步策略：每次按键只做轻量脏标记，编辑内容以
/// [CodeLineEditingController] 为缓冲，250ms 防抖落回文件状态；
/// 保存/草稿/全局搜索等操作前由 [EditorProvider.flushEditBuffer] 显式冲刷。
library widgets.editor_panel;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:re_editor/re_editor.dart';

import '../models/note_file.dart';
import '../providers/cursor_provider.dart';
import '../providers/editor_provider.dart';
import '../providers/file_list_provider.dart';
import '../services/ai_config_service.dart';
import '../services/ai_text_service.dart';
import 'ai_settings_dialog.dart';
import 'ai_text_result_dialog.dart';

/// AI 文本操作类型。
enum _AiAction { summarize, polish, translate }

/// 右侧编辑区域。
class EditorPanel extends StatefulWidget {
  const EditorPanel({super.key});

  @override
  State<EditorPanel> createState() => _EditorPanelState();
}

class _EditorPanelState extends State<EditorPanel> {
  /// 等宽字体栈。
  static const String _monospaceFontFamily = 'SarasaMonoSC';

  /// 内容变更防抖间隔。
  static const Duration _syncDebounce = Duration(milliseconds: 250);

  /// 虚拟化编辑控制器（每个活动文件一个）。
  CodeLineEditingController? _controller;

  /// 查找控制器（绑定到 [_controller]，负责匹配搜索与高亮）。
  CodeFindController? _findController;

  /// [_controller] 对应的文件 ID。
  String? _controllerFileId;

  /// 内容变更防抖定时器。
  Timer? _debounceTimer;

  /// 稳定的编辑器焦点节点：切换文件时 CodeEditor 会重建，
  /// 用外部 FocusNode 避免每次切换都丢失键盘焦点。
  final FocusNode _editorFocusNode = FocusNode();

  /// 控制器内容是否还有未落回文件状态的修改。
  bool _pendingSync = false;

  /// 上一次见到的行数据快照（实例判别内容变化，O(1)）。
  ///
  /// CodeEditor 挂载时 delegate 绑定会触发一次控制器通知，
  /// 用快照判别可避免把这次通知误判为内容编辑。
  CodeLines? _lastCodeLines;

  /// 程序化替换全文期间抑制内容变更回调（外部重载不应标脏）。
  bool _suppressContentChanged = false;

  /// 已应用的外部内容替换计数。
  int _appliedReloadStamp = -1;

  /// 右键菜单控制器。
  late final _EditorSelectionToolbarController _toolbarController =
      _EditorSelectionToolbarController(this);

  /// Provider 引用缓存（dispose 阶段不能再做祖先查找）。
  FileListProvider? _fileListRef;
  EditorProvider? _editorRef;

  /// 当前活动文件是否只读。
  bool get _isReadOnly =>
      _fileListRef?.activeFile?.isReadOnly ?? true;

  @override
  void dispose() {
    // 面板销毁（关闭文件/退出应用）时立即冲刷未到期的编辑缓冲，
    // 避免最后一次输入既未落回文件状态也未进入草稿。
    _debounceTimer?.cancel();
    if (_pendingSync) {
      _pendingSync = false;
      final id = _controllerFileId;
      final controller = _controller;
      if (id != null && controller != null) {
        _fileListRef?.updateContent(id, controller.text);
      }
    }
    _editorRef?.detachEditor(_controllerFileId);
    _findController?.dispose();
    _controller?.dispose();
    _editorFocusNode.dispose();
    _toolbarController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 缓存 Provider 引用，dispose 阶段不能查找祖先
    _fileListRef = context.read<FileListProvider>();
    _editorRef = context.read<EditorProvider>();
    // 延迟到帧后同步，避免在 build 阶段更新 Provider 触发重建异常
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncWithActiveFile();
      }
    });
  }

  /// 同步控制器与当前活动文件。
  ///
  /// 处理三类事件（均在帧后执行，开销 O(1)，与文件大小无关）：
  /// 1. 外部内容替换（外部修改重载、编码切换）：推入新内容；
  /// 2. 活动文件切换：冲刷旧文件缓冲、重建控制器；
  /// 3. 光标位置同步。
  void _syncWithActiveFile() {
    if (!mounted) return;
    final fileList = context.read<FileListProvider>();
    final editor = context.read<EditorProvider>();
    final activeFile = fileList.activeFile;

    if (editor.reloadStamp != _appliedReloadStamp) {
      _appliedReloadStamp = editor.reloadStamp;
      final controller = _controller;
      if (controller != null &&
          activeFile != null &&
          _controllerFileId == activeFile.id &&
          !activeFile.isReadOnly &&
          controller.text != activeFile.content) {
        // 外部内容替换：取消未落盘的防抖，避免旧缓冲覆盖新内容
        _debounceTimer?.cancel();
        _pendingSync = false;
        _suppressContentChanged = true;
        try {
          // 重新推入全文会重置选区；尽量保留原行列位置，避免大文件重载后跳回首行。
          final oldPosition = controller.selection.extent;
          controller.text = activeFile.content;
          _restoreSelection(controller, oldPosition.index, oldPosition.offset);
        } finally {
          _suppressContentChanged = false;
        }
      }
    }

    if (_controllerFileId != activeFile?.id) {
      _rebuildControllers(fileList, editor, activeFile);
      setState(() {});
    }

    _syncCursor();
  }

  /// 重建控制器（文件切换或首个文件打开）。
  ///
  /// 旧文件先冲刷缓冲（文件已关闭时 updateContent 自动跳过），
  /// 再为新文件创建控制器并注入 [EditorProvider]。
  void _rebuildControllers(
    FileListProvider fileList,
    EditorProvider editor,
    NoteFile? activeFile,
  ) {
    final oldFileId = _controllerFileId;
    if (oldFileId != null) {
      _pushContentToProviders(oldFileId);
      editor.detachEditor(oldFileId);
    }
    _debounceTimer?.cancel();
    _pendingSync = false;
    _findController?.dispose();
    _controller?.dispose();
    _findController = null;
    _controller = null;
    _controllerFileId = null;
    _lastCodeLines = null;
    _appliedReloadStamp = editor.reloadStamp;

    if (activeFile == null) return;
    final controller = CodeLineEditingController.fromText(
      activeFile.content,
      CodeLineOptions(lineBreak: _detectLineBreak(activeFile.content)),
    );
    // 大小写敏感默认开启，与旧版查找行为一致
    final findController = CodeFindController(
      controller,
      CodeFindValue(
        option: CodeFindOption(
          pattern: '',
          caseSensitive: true,
          regex: editor.useRegex,
        ),
        replaceMode: false,
      ),
    );
    controller.addListener(_onControllerChanged);
    _controller = controller;
    _findController = findController;
    _controllerFileId = activeFile.id;
    _lastCodeLines = controller.codeLines;
    editor.attachEditor(
      fileId: activeFile.id,
      findController: findController,
      flush: _flushToProviders,
    );
    // 查找栏处于打开状态时恢复关键字（跨文件查找场景）
    if (editor.showFindReplace) {
      editor.restoreFindState(findController);
    }
    _syncCursor();
  }

  /// 控制器变化回调：光标同步 + 内容变化检测。
  ///
  /// 内容变化通过与上次快照的 [CodeLines] 实例判别（O(1)），
  /// 纯光标/选区变化不会触发防抖同步。
  void _onControllerChanged() {
    final controller = _controller;
    if (controller == null || !mounted) return;
    _syncCursor();
    final codeLines = controller.codeLines;
    final contentChanged =
        _lastCodeLines != null && !identical(codeLines, _lastCodeLines);
    _lastCodeLines = codeLines;
    if (_suppressContentChanged) return;
    if (contentChanged) {
      _onContentChanged();
    }
  }

  /// 内容变更回调：立即标脏，防抖落回文件状态。
  void _onContentChanged() {
    final id = _controllerFileId;
    if (id == null) return;
    context.read<FileListProvider>().markContentDirty(id);
    // 编辑后旧的匹配偏移已失效：立即标记为 dirty，禁用替换/导航，
    // 直到查找控制器在隔离 isolate 中完成新一轮搜索。
    final findValue = _findController?.value;
    if (findValue?.result != null && !findValue!.result!.dirty) {
      _findController!.value = findValue.copyWith(
        result: findValue.result!.copyWith(dirty: true),
      );
    }
    _pendingSync = true;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_syncDebounce, _flushToProviders);
  }

  /// 将编辑缓冲内容落回文件状态（防抖到期或显式冲刷时调用）。
  void _flushToProviders() {
    _debounceTimer?.cancel();
    if (!_pendingSync) return;
    final id = _controllerFileId;
    if (id == null) return;
    _pendingSync = false;
    _pushContentToProviders(id);
  }

  /// 把控制器全文写入文件状态（一次性 O(n)，仅限低频调用）。
  void _pushContentToProviders(String id) {
    final controller = _controller;
    if (controller == null || _controllerFileId != id) return;
    context.read<FileListProvider>().updateContent(id, controller.text);
  }

  /// 同步光标位置与选中文本（O(1)，不扫描文本）。
  void _syncCursor() {
    if (!mounted) return;
    final controller = _controller;
    final cursor = context.read<CursorProvider>();
    final editor = context.read<EditorProvider>();
    if (controller == null) {
      editor.setSelectedText('');
      cursor.update(1, 1, 0);
      return;
    }
    final selection = controller.selection;
    final line = selection.extentIndex + 1;
    final column = selection.extentOffset + 1;
    cursor.update(line, column, _selectionLength(controller));
    // 选中文本供查找预填与 AI 操作使用
    editor.setSelectedText(
      selection.isCollapsed ? '' : controller.selectedText,
    );
  }

  /// 由选区结构计算选中文本长度（不构造选中文本字符串）。
  int _selectionLength(CodeLineEditingController controller) {
    final selection = controller.selection;
    if (selection.isCollapsed) return 0;
    if (selection.isSameLine) {
      return (selection.extentOffset - selection.baseOffset).abs();
    }
    final codeLines = controller.codeLines;
    final breakLength = controller.options.lineBreak.value.length;
    var length = codeLines[selection.startIndex].length - selection.startOffset;
    // 跨越的每一个换行符都属于选区内容（包含 start 行之后、end 行之前的边界）。
    length += (selection.endIndex - selection.startIndex) * breakLength;
    for (var i = selection.startIndex + 1; i < selection.endIndex; i++) {
      length += codeLines[i].length;
    }
    length += selection.endOffset;
    return length;
  }

  /// 在替换全文后把光标恢复到尽可能接近原位置的行列。
  void _restoreSelection(
    CodeLineEditingController controller,
    int lineIndex,
    int offset,
  ) {
    final lines = controller.codeLines;
    if (lines.isEmpty) return;
    final index = lineIndex.clamp(0, lines.length - 1);
    final lineLength = lines[index].length;
    controller.value = CodeLineEditingValue(
      codeLines: lines,
      selection: CodeLineSelection.collapsed(
        index: index,
        offset: offset.clamp(0, lineLength),
      ),
    );
  }

  /// 从内容开头检测换行符风格（CRLF 文件保存时保持原样）。
  TextLineBreak _detectLineBreak(String content) {
    final crIndex = content.indexOf('\r');
    if (crIndex < 0) return TextLineBreak.lf;
    if (crIndex + 1 < content.length && content[crIndex + 1] == '\n') {
      return TextLineBreak.crlf;
    }
    return TextLineBreak.cr;
  }

  /// 启动 AI 文本操作：捕获选区快照，弹出结果对话框。
  void _startAiAction(_AiAction action) {
    final controller = _controller;
    if (controller == null) return;
    final selection = controller.selection;
    if (selection.isCollapsed) return;
    // 捕获快照前先冲刷缓冲，使文件内容与编辑器一致，
    // 便于陈旧守卫同时校验两处状态
    _flushToProviders();
    final content = controller.text;
    final text = controller.selectedText;
    final fileId = context.read<FileListProvider>().activeFile?.id;

    final config = context.read<AiConfigService>().config;
    if (!config.isConfigured) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('AI 接口未配置，请先在设置中完成配置')),
      );
      AiSettingsDialog.show(context);
      return;
    }

    final service = context.read<AiTextService>();
    final (label, allowKeepOriginal) = switch (action) {
      _AiAction.summarize => ('摘要', false),
      _AiAction.polish => ('润色', false),
      _AiAction.translate => ('翻译', true),
    };
    AiTextResultDialog.show(
      context,
      actionLabel: label,
      allowKeepOriginal: allowKeepOriginal,
      task: () => switch (action) {
        _AiAction.summarize => service.summarize(text, config),
        _AiAction.polish => service.polish(text, config),
        _AiAction.translate => service.translate(text, config),
      },
      onApply: (result, keepOriginal) =>
          _applyAiResult(fileId, selection, content, result, keepOriginal),
    );
  }

  /// 将 AI 结果应用到编辑器（替换选区或在选区后插入）。
  ///
  /// 通过控制器操作完成（可撤销）；陈旧守卫：弹窗期间内容若变化，
  /// 选区偏移不再可靠，拒绝应用。
  void _applyAiResult(
    String? fileId,
    CodeLineSelection selection,
    String contentAtInvocation,
    String result,
    bool keepOriginal,
  ) {
    if (!mounted) return;
    final controller = _controller;
    final fileList = context.read<FileListProvider>();
    final activeFile = fileList.activeFile;
    if (controller == null || activeFile == null) return;
    if (activeFile.id != fileId) return;
    if (activeFile.isReadOnly) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('只读文件不能修改')),
      );
      return;
    }
    // 陈旧守卫：编辑缓冲与文件状态任一变化（弹窗期间用户输入、
    // 外部修改重载等）都意味着选区偏移不再可靠
    if (controller.text != contentAtInvocation ||
        activeFile.content != contentAtInvocation) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('文件内容已变化，无法应用结果')),
      );
      return;
    }
    if (keepOriginal) {
      // 在选区之后插入译文，沿用文件换行符并避免与相邻文字粘连
      final lineEnding = controller.options.lineBreak.value;
      final codeLines = controller.codeLines;
      // 选区结束位置不在行首 → 前一个字符不是换行，需要补换行
      final needsLeading = selection.endOffset > 0;
      // 选区结束位置不在行尾 → 后一个字符不是换行，需要补换行
      final needsTrailing =
          selection.endOffset < codeLines[selection.endIndex].length;
      final insertion = '${needsLeading ? lineEnding : ''}'
          '$result${needsTrailing ? lineEnding : ''}';
      controller.replaceSelection(
        insertion,
        CodeLineSelection.collapsed(
          index: selection.endIndex,
          offset: selection.endOffset,
        ),
      );
    } else {
      controller.replaceSelection(result, selection);
    }
  }

  /// 处理 Ctrl/Cmd + 滚轮调节字体大小。
  bool _handlePointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      final isCtrlDown = HardwareKeyboard.instance.logicalKeysPressed
              .contains(LogicalKeyboardKey.controlLeft) ||
          HardwareKeyboard.instance.logicalKeysPressed
              .contains(LogicalKeyboardKey.controlRight);
      final isCmdDown = HardwareKeyboard.instance.logicalKeysPressed
              .contains(LogicalKeyboardKey.metaLeft) ||
          HardwareKeyboard.instance.logicalKeysPressed
              .contains(LogicalKeyboardKey.metaRight);
      if (isCtrlDown || isCmdDown) {
        final editor = context.read<EditorProvider>();
        // 滚轮向上放大，向下缩小
        final delta = -event.scrollDelta.dy / 50;
        editor.adjustFontSize(delta);
        return true;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final fileList = context.watch<FileListProvider>();
    final editor = context.watch<EditorProvider>();
    final activeFile = fileList.activeFile;

    if (activeFile == null) {
      return const Center(
        child: Text(
          '没有打开的文件\n按 Ctrl+N 新建，Ctrl+O 打开',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 16, color: Colors.grey),
        ),
      );
    }

    final controller = _controller;
    // 控制器随活动文件在帧后重建，切换的首帧先渲染空白避免错配
    if (controller == null || _controllerFileId != activeFile.id) {
      return const SizedBox.expand();
    }

    return Listener(
      onPointerSignal: (event) {
        _handlePointerSignal(event);
      },
      child: Column(
        children: [
          // 只读大文件横幅
          if (activeFile.isReadOnly)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: Row(
                children: [
                  Icon(
                    Icons.lock_outline,
                    size: 14,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '大文件 · 只读模式，仅显示开头部分，不可编辑或保存',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          Expanded(
            child: Container(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: CodeEditor(
                controller: controller,
                readOnly: activeFile.isReadOnly,
                // 与旧版 TextField 行为一致：打开文件不自动抢占焦点
                autofocus: false,
                // 超长单行渲染上限（如压缩 JSON），超出部分整行简化渲染
                maxLengthSingleLineRendering: 100000,
                autocompleteSymbols: false,
                wordWrap: true,
                // Ctrl+F/Ctrl+S/Esc 等交给应用层快捷键，避免编辑器吞键
                shortcutsActivatorsBuilder: const _PanelShortcutsActivators(),
                // 查找栏隐藏时不把查找控制器交给 CodeEditor：re_editor 在
                // findController.value != null 时会禁用超长单行简化渲染，
                // 普通编辑状态下应保持该大文件保护。
                findController: editor.showFindReplace ? _findController : null,
                focusNode: _editorFocusNode,
                toolbarController: _toolbarController,
                padding: const EdgeInsets.all(16),
                style: CodeEditorStyle(
                  fontSize: editor.fontSize,
                  fontFamily: _monospaceFontFamily,
                  fontHeight: 1.5,
                  textColor: Theme.of(context).colorScheme.onSurface,
                  backgroundColor: Colors.transparent,
                  cursorColor: Theme.of(context).colorScheme.primary,
                  selectionColor: TextSelectionTheme.of(context).selectionColor,
                  highlightColor: Colors.yellow.withValues(alpha: 0.4),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 编辑器面板快捷键过滤。
///
/// 禁用编辑器内置的查找/替换/保存/Esc 快捷键（改由应用层处理），
/// 其余（复制粘贴、撤销重做、光标移动等）保持 re_editor 默认绑定。
class _PanelShortcutsActivators extends CodeShortcutsActivatorsBuilder {
  const _PanelShortcutsActivators();

  @override
  List<ShortcutActivator>? build(CodeShortcutType type) {
    switch (type) {
      case CodeShortcutType.find:
      case CodeShortcutType.findToggleMatchCase:
      case CodeShortcutType.findToggleRegex:
      case CodeShortcutType.replace:
      case CodeShortcutType.save:
      case CodeShortcutType.esc:
        return null;
      default:
        return const DefaultCodeShortcutsActivatorsBuilder().build(type);
    }
  }
}

/// 编辑器右键菜单控制器：默认编辑项 + 有选区时追加 AI 操作。
class _EditorSelectionToolbarController implements SelectionToolbarController {
  _EditorSelectionToolbarController(this._state);

  final _EditorPanelState _state;

  OverlayEntry? _entry;

  @override
  void show({
    required BuildContext context,
    required CodeLineEditingController controller,
    required TextSelectionToolbarAnchors anchors,
    Rect? renderRect,
    required LayerLink layerLink,
    required ValueNotifier<bool> visibility,
  }) {
    hide(_state.context);
    final overlay = Overlay.maybeOf(_state.context, rootOverlay: true);
    if (overlay == null) return;
    final hasSelection = !controller.selection.isCollapsed;
    final isReadOnly = _state._isReadOnly;

    final buttonItems = <ContextMenuButtonItem>[
      if (hasSelection)
        ContextMenuButtonItem(
          label: '复制',
          onPressed: () => _runAndDismiss(() => controller.copy()),
        ),
      if (!isReadOnly)
        ContextMenuButtonItem(
          label: '粘贴',
          onPressed: () => _runAndDismiss(controller.paste),
        ),
      ContextMenuButtonItem(
        label: '全选',
        onPressed: () => _runAndDismiss(controller.selectAll),
      ),
      if (hasSelection && !isReadOnly) ...[
        ContextMenuButtonItem(
          label: 'AI 摘要',
          onPressed: () => _runAi(_AiAction.summarize),
        ),
        ContextMenuButtonItem(
          label: 'AI 润色',
          onPressed: () => _runAi(_AiAction.polish),
        ),
        ContextMenuButtonItem(
          label: 'AI 翻译',
          onPressed: () => _runAi(_AiAction.translate),
        ),
      ],
    ];

    final editorContext = _state.context;
    final entry = OverlayEntry(
      builder: (_) => TapRegion(
        onTapOutside: (_) => hide(editorContext),
        child: AdaptiveTextSelectionToolbar.buttonItems(
          anchors: anchors,
          buttonItems: buttonItems,
        ),
      ),
    );
    overlay.insert(entry);
    _entry = entry;
  }

  @override
  void hide(BuildContext context) {
    _entry?.remove();
    _entry = null;
  }

  /// 执行控制器操作并关闭菜单。
  void _runAndDismiss(void Function() action) {
    hide(_state.context);
    action();
  }

  /// 执行 AI 操作并关闭菜单。
  void _runAi(_AiAction action) {
    hide(_state.context);
    _state._startAiAction(action);
  }

  /// 释放残留的浮层。
  void dispose() {
    _entry?.remove();
    _entry = null;
  }
}
