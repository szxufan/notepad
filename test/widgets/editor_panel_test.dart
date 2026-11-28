/// 编辑器面板测试：大文件冒烟与内容同步策略。
///
/// 验证虚拟化控制器接管后的关键行为：
/// - 数万行内容构建/冲刷后完整性；
/// - 编辑缓冲 250ms 防抖落回文件状态（脏标记即时）；
/// - CRLF 文件换行风格保持；
/// - 外部内容替换推入编辑器缓冲；
/// - 切换文件时冲刷旧文件缓冲。
library widgets.editor_panel_test;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notepad/models/note_file.dart';
import 'package:notepad/providers/cursor_provider.dart';
import 'package:notepad/providers/editor_provider.dart';
import 'package:notepad/providers/file_list_provider.dart';
import 'package:notepad/services/file_service.dart';
import 'package:notepad/widgets/editor_panel.dart';
import 'package:provider/provider.dart';
import 'package:re_editor/re_editor.dart';

void main() {
  late FileListProvider fileList;
  late EditorProvider editor;
  late CursorProvider cursor;

  setUp(() {
    fileList = FileListProvider(fileService: FileService());
    editor = EditorProvider();
    cursor = CursorProvider();
  });

  NoteFile loadFile(String id, String content) {
    final file = NoteFile(
      id: id,
      title: '$id.txt',
      content: content,
      diskContent: content,
      lastModified: DateTime.now(),
    );
    fileList.loadFromDrafts([file]);
    return file;
  }

  Future<void> pumpEditor(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FileListProvider>.value(value: fileList),
          ChangeNotifierProvider<EditorProvider>.value(value: editor),
          ChangeNotifierProvider<CursorProvider>.value(value: cursor),
        ],
        child: const MaterialApp(home: Scaffold(body: EditorPanel())),
      ),
    );
    // 帧后同步会创建编辑控制器并渲染编辑器
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
  }

  CodeLineEditingController editorController(WidgetTester tester) {
    return tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!;
  }

  testWidgets('5 万行内容构建后应完整保留', (tester) async {
    final buffer = StringBuffer();
    for (var i = 0; i < 50000; i++) {
      buffer.writeln('line $i');
    }
    final content = buffer.toString();
    loadFile('big', content);
    await pumpEditor(tester);

    expect(find.byType(CodeEditor), findsOneWidget);
    expect(editorController(tester).text, content);
    // 末尾换行符按编辑器惯例多计一个空行
    expect(editorController(tester).lineCount, 50001);

    // 显式冲刷后文件内容应保持一致
    editor.flushEditBuffer();
    expect(fileList.activeFile!.content, content);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('编辑缓冲应在防抖后落回文件状态且即时标脏', (tester) async {
    loadFile('test', 'hello world');
    await pumpEditor(tester);
    final controller = editorController(tester);

    // 模拟一次用户编辑：在 offset 5 插入 'X'
    controller.replaceSelection(
      'X',
      const CodeLineSelection.collapsed(index: 0, offset: 5),
    );
    await tester.pump();

    // 脏标记即时生效，内容尚未落回
    expect(fileList.activeFile!.isDirty, true);
    expect(fileList.activeFile!.content, 'hello world');

    // 防抖 250ms 后内容落回
    await tester.pump(const Duration(milliseconds: 300));
    expect(fileList.activeFile!.content, 'helloX world');
  });

  testWidgets('撤销回原内容后应清除脏标记', (tester) async {
    loadFile('test', 'hello world');
    await pumpEditor(tester);
    final controller = editorController(tester);

    controller.replaceSelection(
      'X',
      const CodeLineSelection.collapsed(index: 0, offset: 5),
    );
    await tester.pump();
    expect(fileList.activeFile!.isDirty, true);

    controller.undo();
    await tester.pump(const Duration(milliseconds: 300));
    expect(fileList.activeFile!.content, 'hello world');
    expect(fileList.activeFile!.isDirty, false);
  });

  testWidgets('跨行选区长度应包含换行符', (tester) async {
    loadFile('test', 'abc\ndef');
    await pumpEditor(tester);
    final controller = editorController(tester);

    controller.selection = const CodeLineSelection(
      baseIndex: 0,
      baseOffset: 0,
      extentIndex: 1,
      extentOffset: 3,
    );
    await tester.pump();

    // 'abc' + '\n' + 'def' = 7
    expect(cursor.selectionLength, 7);
  });

  testWidgets('面板销毁前应冲刷未到期的编辑缓冲', (tester) async {
    loadFile('test', 'hello world');
    await pumpEditor(tester);
    final controller = editorController(tester);

    controller.replaceSelection(
      'X',
      const CodeLineSelection.collapsed(index: 0, offset: 5),
    );
    await tester.pump();
    expect(fileList.activeFile!.content, 'hello world');

    // 不等防抖到期就卸载面板
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
    expect(fileList.activeFile!.content, 'helloX world');
  });

  testWidgets('CRLF 文件编辑后应保持换行风格', (tester) async {
    loadFile('crlf', '你好\r\nworld');
    await pumpEditor(tester);
    final controller = editorController(tester);

    editor.flushEditBuffer();
    expect(fileList.activeFile!.content, '你好\r\nworld');

    // 在第一行末尾（offset 2）插入文本，换行风格应保持 CRLF
    controller.replaceSelection(
      '!',
      const CodeLineSelection.collapsed(index: 0, offset: 2),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(fileList.activeFile!.content, '你好!\r\nworld');
  });

  testWidgets('外部内容替换应推入编辑器缓冲', (tester) async {
    final file = loadFile('test', '旧内容');
    await pumpEditor(tester);

    fileList.applyExternalReload(file.id, '外部新内容');
    editor.replaceEditorContent(file.id, '外部新内容');
    await tester.pump();
    await tester.pump();

    expect(editorController(tester).text, '外部新内容');
    expect(fileList.activeFile!.content, '外部新内容');
    expect(fileList.activeFile!.isDirty, false);
  });

  testWidgets('切换文件应冲刷旧文件缓冲', (tester) async {
    // loadFromDrafts 是整体替换，两个文件需一次载入
    fileList.loadFromDrafts([
      NoteFile(
        id: 'a',
        title: 'a.txt',
        content: '文件 A 内容',
        diskContent: '文件 A 内容',
        lastModified: DateTime.now(),
      ),
      NoteFile(
        id: 'b',
        title: 'b.txt',
        content: '文件 B 内容',
        diskContent: '文件 B 内容',
        lastModified: DateTime.now(),
      ),
    ]);
    await pumpEditor(tester);
    final controllerA = editorController(tester);

    // 编辑文件 A 后立即切换（未等防抖到期）
    controllerA.replaceSelection(
      'X',
      const CodeLineSelection.collapsed(index: 0, offset: 5),
    );
    await tester.pump();
    fileList.switchToFile('b');
    await tester.pump();
    await tester.pump();

    // 在 offset 5 插入的 'X' 应已随切换冲刷落回文件 A
    expect(fileList.getFile('a')!.content, '文件 A X内容');
    expect(fileList.activeFile!.id, 'b');
    expect(editorController(tester).text, '文件 B 内容');
  });
}
