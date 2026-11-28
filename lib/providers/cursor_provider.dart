/// 光标位置状态管理。
///
/// 独立的轻量通知器：光标/选区变化只通知状态栏，
/// 避免编辑器全局重建（EditorProvider 刻意不在选区变化时通知）。
///
/// 行列值由编辑器面板基于虚拟化控制器预计算后传入，
/// 这里不再扫描文本内容，保证超大文件下每次按键 O(1)。
library providers.cursor_provider;

import 'package:flutter/foundation.dart';

/// 光标位置 Provider。
class CursorProvider extends ChangeNotifier {
  /// 当前行号（1-based）。
  int _line = 1;

  /// 当前列号（1-based）。
  int _column = 1;

  /// 选中文本长度（无选区时为 0）。
  int _selectionLength = 0;

  /// 获取当前行号。
  int get line => _line;

  /// 获取当前列号。
  int get column => _column;

  /// 获取选中文本长度。
  int get selectionLength => _selectionLength;

  /// 根据编辑器预计算的光标数据更新状态。
  ///
  /// 值未变化时不通知，避免无意义的重建。
  void update(int line, int column, int selectionLength) {
    final safeLine = line < 1 ? 1 : line;
    final safeColumn = column < 1 ? 1 : column;
    final safeLength = selectionLength < 0 ? 0 : selectionLength;
    if (safeLine == _line &&
        safeColumn == _column &&
        safeLength == _selectionLength) {
      return;
    }
    _line = safeLine;
    _column = safeColumn;
    _selectionLength = safeLength;
    notifyListeners();
  }
}
