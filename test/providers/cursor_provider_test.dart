import 'package:flutter_test/flutter_test.dart';
import 'package:notepad/providers/cursor_provider.dart';

void main() {
  late CursorProvider cursor;

  setUp(() {
    cursor = CursorProvider();
  });

  group('CursorProvider', () {
    test('初始状态应为第 1 行第 1 列无选区', () {
      expect(cursor.line, 1);
      expect(cursor.column, 1);
      expect(cursor.selectionLength, 0);
    });

    test('单行文本光标位置应正确', () {
      // 编辑器传入 1-based 行列
      cursor.update(1, 6, 0);

      expect(cursor.line, 1);
      expect(cursor.column, 6);
    });

    test('多行文本光标行列应正确', () {
      cursor.update(2, 4, 0);

      expect(cursor.line, 2);
      expect(cursor.column, 4);
    });

    test('选区应统计选中长度', () {
      cursor.update(1, 5, 3);

      expect(cursor.selectionLength, 3);
      expect(cursor.line, 1);
      expect(cursor.column, 5);
    });

    test('值未变化时不应通知', () {
      var notifications = 0;
      cursor.addListener(() => notifications++);

      cursor.update(1, 6, 0);
      expect(notifications, 1);

      cursor.update(1, 6, 0);
      expect(notifications, 1);

      cursor.update(1, 4, 0);
      expect(notifications, 2);
    });
  });
}
