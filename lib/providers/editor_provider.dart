/// 编辑器状态管理。
///
/// 管理字体大小、查找替换功能的状态，并持有编辑器面板注入的
/// 虚拟化编辑控制器（re_editor）引用，作为 UI 层与编辑器之间的桥梁。
///
/// 单文件查找替换由 re_editor 的 [CodeFindController] 负责
/// （隔离 isolate 中执行，不阻塞 UI）；本类只维护查找栏 UI 所需的镜像状态。
library providers.editor_provider;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:re_editor/re_editor.dart';

import '../models/note_file.dart';

/// 全局搜索结果项。
class GlobalSearchResult {
  /// 匹配所在文件的 ID。
  final String fileId;

  /// 匹配所在文件的标题。
  final String fileTitle;

  /// 该文件中所有匹配位置。
  final List<TextRange> matches;

  /// 首个匹配周围的文本预览。
  final String preview;

  GlobalSearchResult({
    required this.fileId,
    required this.fileTitle,
    required this.matches,
    required this.preview,
  });

  /// 该文件中的匹配数量。
  int get matchCount => matches.length;
}

/// 编辑器 Provider。
class EditorProvider extends ChangeNotifier {
  EditorProvider();

  /// 默认字体大小。
  static const double defaultFontSize = 14.0;

  /// 最小字体大小。
  static const double minFontSize = 8.0;

  /// 最大字体大小。
  static const double maxFontSize = 48.0;

  /// 字体大小调节步长。
  static const double fontSizeStep = 1.0;

  /// 全局搜索单文件匹配数量上限。
  ///
  /// 防止大文件搜索产生海量匹配导致卡顿/内存溢出，超出部分不再计入。
  static const int maxMatchesPerFile = 1000;

  /// 当前字体大小。
  double _fontSize = defaultFontSize;

  /// 获取当前字体大小。
  double get fontSize => _fontSize;

  /// 是否显示查找替换栏。
  bool _showFindReplace = false;

  /// 获取是否显示查找替换栏。
  bool get showFindReplace => _showFindReplace;

  /// 查找文本（查找栏镜像状态，实际搜索由 CodeFindController 执行）。
  String _findText = '';

  /// 获取查找文本。
  String get findText => _findText;

  /// 替换文本（镜像状态）。
  String _replaceText = '';

  /// 获取替换文本。
  String get replaceText => _replaceText;

  /// 是否使用正则表达式匹配。
  bool _useRegex = false;

  /// 获取是否使用正则表达式匹配。
  bool get useRegex => _useRegex;

  /// 正则表达式错误信息（null 表示合法）。
  String? _findError;

  /// 获取正则表达式错误信息。
  String? get findError => _findError;

  /// 当前活动文件的 ID。
  ///
  /// 与注入的编辑器会话一一对应，无活动文件时为 null。
  String? get currentFileId => _editingFileId;

  /// 编辑器当前选中的文本（由 EditorPanel 同步）。
  ///
  /// 仅作为打开查找栏时的预填来源；同步时**不触发** [notifyListeners]，
  /// 避免鼠标拖动选区导致的全局重建。
  String _selectedText = '';

  /// 获取编辑器当前选中的文本。
  String get selectedText => _selectedText;

  // === 编辑器会话（由 EditorPanel 注入） ===

  /// 活动文件的查找控制器（实际搜索逻辑所在地）。
  CodeFindController? _findController;

  /// 获取活动文件的查找控制器（无活动文件时为 null）。
  ///
  /// 供查找栏读取匹配计数/驱动导航；查找栏自身不创建控制器。
  CodeFindController? get findController => _findController;

  /// 活动文件的 ID（与控制器一一对应）。
  String? _editingFileId;

  /// 内容防抖同步回调（EditorPanel 提供，将控制器文本落回 Provider）。
  void Function()? _flushHandler;

  /// 外部内容替换计数器（外部修改重载/编码切换时递增）。
  ///
  /// EditorPanel 监听该值，把文件内容重新推入编辑控制器。
  int _reloadStamp = 0;

  /// 获取外部内容替换计数器。
  int get reloadStamp => _reloadStamp;

  /// 注入活动文件的编辑器会话。
  ///
  /// 通知监听者：查找栏据此重新绑定到新注入的控制器，避免持有已释放的旧控制器。
  void attachEditor({
    required String fileId,
    required CodeFindController findController,
    required void Function() flush,
  }) {
    _editingFileId = fileId;
    _findController = findController;
    _flushHandler = flush;
    notifyListeners();
  }

  /// 解除编辑器会话注入。
  ///
  /// 仅当文件 ID 匹配时生效，避免文件切换时误删新会话。
  void detachEditor(String? fileId) {
    if (_editingFileId != fileId) return;
    _editingFileId = null;
    _findController = null;
    _flushHandler = null;
    notifyListeners();
  }

  /// 将编辑缓冲区的未同步内容立即落回文件状态。
  ///
  /// 保存、草稿自动保存、全局搜索等依赖完整内容的操作前必须调用。
  void flushEditBuffer() {
    _flushHandler?.call();
  }

  /// 活动文件内容被外部替换（外部修改重载、编码切换）时调用。
  ///
  /// 递增替换计数，编辑器面板据此把新内容推入编辑控制器。
  void replaceEditorContent(String fileId, String content) {
    if (_editingFileId != fileId) return;
    _reloadStamp++;
    notifyListeners();
  }

  /// 同步编辑器选中文本。
  ///
  /// 无有效选区时传入空字符串。该方法刻意不通知监听者。
  void setSelectedText(String text) {
    _selectedText = text;
  }

  /// 增大字体大小。
  void increaseFontSize() {
    if (_fontSize < maxFontSize) {
      _fontSize = (_fontSize + fontSizeStep).clamp(minFontSize, maxFontSize);
      notifyListeners();
    }
  }

  /// 减小字体大小。
  void decreaseFontSize() {
    if (_fontSize > minFontSize) {
      _fontSize = (_fontSize - fontSizeStep).clamp(minFontSize, maxFontSize);
      notifyListeners();
    }
  }

  /// 通过滚轮调节字体大小。
  ///
  /// [delta] 为滚轮滚动量，正值放大，负值缩小。
  void adjustFontSize(double delta) {
    final newSize = (_fontSize + delta).clamp(minFontSize, maxFontSize);
    if (newSize != _fontSize) {
      _fontSize = newSize;
      notifyListeners();
    }
  }

  /// 显示查找替换栏。
  ///
  /// 若编辑器存在有效选区，则用选中文本预填查找框（覆盖原有内容）。
  /// 预填直接写镜像并同步查找控制器，全程只通知一次。
  void showFind() {
    final selected = _selectedText;
    if (selected.isNotEmpty) {
      _findText = selected;
      _recomputeFindError();
      final findController = _findController;
      if (findController != null) {
        _syncFindInput(findController, selected);
      }
    }
    _showFindReplace = true;
    notifyListeners();
  }

  /// 隐藏查找替换栏。
  void hideFindReplace() {
    _showFindReplace = false;
    _findText = '';
    _replaceText = '';
    _findError = null;
    // 保留 _useRegex，下次打开时保持上次模式
    // 清空查找模式，编辑器高亮随之消失
    final findController = _findController;
    if (findController != null) {
      findController.value = _emptyFindValue(
        regex: findController.value?.option.regex ?? false,
      );
      // 输入框内容也必须清空：TextEditingController 仅在文本变化时通知，
      // 否则下次预填相同关键字时不会触发新的搜索。
      findController.findInputController.text = '';
      findController.replaceInputController.text = '';
    }
    notifyListeners();
  }

  /// 切换查找替换栏显示状态。
  void toggleFindReplace() {
    if (_showFindReplace) {
      hideFindReplace();
    } else {
      showFind();
    }
  }

  /// 设置查找文本并同步到查找控制器。
  void setFindText(String text) {
    _findText = text;
    _recomputeFindError();
    final findController = _findController;
    if (findController != null) {
      _syncFindInput(findController, text);
    }
    notifyListeners();
  }

  /// 将镜像状态恢复到新注入的查找控制器（切换文件后重建控制器时调用）。
  void restoreFindState(CodeFindController controller) {
    if (!_showFindReplace) return;
    _syncFindInput(controller, _findText);
    if (controller.replaceInputController.text != _replaceText) {
      controller.replaceInputController.text = _replaceText;
    }
  }

  /// 把关键字写入查找控制器，并保证一定触发一次搜索。
  ///
  /// TextEditingController 仅在文本变化时通知，而隐藏查找栏会清空
  /// CodeFindValue.pattern 却可能保留输入框文本；若只做相等判断，
  /// 同一关键字再次打开/预填时不会重新搜索。这里在模式不一致时
  /// 先把输入框置空再写回，确保 pattern 变化触发重新搜索。
  void _syncFindInput(CodeFindController controller, String text) {
    final input = controller.findInputController;
    if (input.text == text && controller.value?.option.pattern == text) return;
    input.text = '';
    if (text.isEmpty) {
      // 清空到空串不会产生通知，先写入占位值以触发 pattern 变化。
      input.text = '\u200b';
    }
    input.text = text;
  }

  /// 设置替换文本并同步到查找控制器。
  void setReplaceText(String text) {
    _replaceText = text;
    final findController = _findController;
    if (findController != null &&
        findController.replaceInputController.text != text) {
      findController.replaceInputController.text = text;
    }
    notifyListeners();
  }

  /// 设置是否使用正则表达式并同步到查找控制器。
  void setUseRegex(bool value) {
    if (_useRegex == value) return;
    _useRegex = value;
    _recomputeFindError();
    final option = _findController?.value?.option;
    if (option != null && option.regex != value) {
      _findController?.toggleRegex();
    }
    notifyListeners();
  }

  /// 跳转到下一个匹配项。
  void findNext() {
    _findController?.nextMatch();
  }

  /// 跳转到上一个匹配项。
  void findPrevious() {
    _findController?.previousMatch();
  }

  /// 替换当前匹配项。
  void replaceMatch() {
    _findController?.replaceMatch();
  }

  /// 替换所有匹配项。
  void replaceAllMatches() {
    _findController?.replaceAllMatches();
  }

  /// 计算查找正则的合法性错误信息。
  void _recomputeFindError() {
    if (!_useRegex || _findText.isEmpty) {
      _findError = null;
      return;
    }
    try {
      RegExp(_findText);
      _findError = null;
    } on FormatException catch (e) {
      _findError = e.message;
    }
  }

  /// 构造空的查找值（保留大小写敏感默认开启以与旧版行为一致）。
  CodeFindValue _emptyFindValue({required bool regex}) {
    return CodeFindValue(
      option: CodeFindOption(
        pattern: '',
        caseSensitive: true,
        regex: regex,
      ),
      replaceMode: false,
    );
  }

  // === 全局搜索 ===

  /// 是否显示全局搜索面板。
  bool _showGlobalSearch = false;

  /// 获取是否显示全局搜索面板。
  bool get showGlobalSearch => _showGlobalSearch;

  /// 全局搜索结果列表。
  List<GlobalSearchResult> _globalSearchResults = [];

  /// 获取全局搜索结果列表。
  List<GlobalSearchResult> get globalSearchResults => _globalSearchResults;

  /// 全局搜索查询文本。
  String _globalSearchText = '';

  /// 获取全局搜索查询文本。
  String get globalSearchText => _globalSearchText;

  /// 全局搜索正则错误信息（null 表示合法）。
  String? _globalSearchError;

  /// 获取全局搜索正则错误信息。
  String? get globalSearchError => _globalSearchError;

  /// 显示全局搜索面板。
  void showGlobalSearchPanel() {
    _showGlobalSearch = true;
    notifyListeners();
  }

  /// 隐藏全局搜索面板。
  void hideGlobalSearchPanel() {
    _showGlobalSearch = false;
    notifyListeners();
  }

  /// 执行全局搜索。
  ///
  /// [files] 为所有打开的文件列表，[query] 为搜索文本。
  void performGlobalSearch(List<NoteFile> files, String query) {
    _globalSearchText = query;
    _globalSearchError = null;

    if (query.isEmpty) {
      _globalSearchResults = [];
      notifyListeners();
      return;
    }

    final results = <GlobalSearchResult>[];

    for (final file in files) {
      if (file.content.isEmpty) continue;
      final matches = _searchContent(file.content, query);
      if (matches.isEmpty) continue;
      results.add(GlobalSearchResult(
        fileId: file.id,
        fileTitle: file.title,
        matches: matches,
        preview: _buildPreview(file.content, matches.first),
      ));
    }

    _globalSearchResults = results;
    notifyListeners();
  }

  /// 搜索内容，返回所有匹配位置（全局搜索用）。
  List<TextRange> _searchContent(String content, String query) {
    if (query.isEmpty || content.isEmpty) return [];
    if (_useRegex) {
      try {
        final regex = RegExp(query);
        return regex
            .allMatches(content)
            .take(maxMatchesPerFile)
            .map((m) => TextRange(start: m.start, end: m.end))
            .toList();
      } on FormatException catch (e) {
        _globalSearchError = e.message;
        return [];
      }
    }
    final matches = <TextRange>[];
    var start = 0;
    while (true) {
      final index = content.indexOf(query, start);
      if (index < 0) break;
      matches.add(TextRange(start: index, end: index + query.length));
      if (matches.length >= maxMatchesPerFile) break;
      start = index + query.length;
      if (query.isEmpty) break;
    }
    return matches;
  }

  /// 构建匹配预览文本。
  String _buildPreview(String content, TextRange range) {
    const int contextChars = 30;
    final previewStart = (range.start - contextChars).clamp(0, content.length);
    final previewEnd = (range.end + contextChars).clamp(0, content.length);
    var preview = content.substring(previewStart, previewEnd);
    // 替换换行符为空格，使预览单行显示
    preview = preview.replaceAll(RegExp(r'\r?\n'), ' ');
    return preview;
  }
}
