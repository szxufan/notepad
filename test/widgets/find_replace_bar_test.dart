/// 查找替换栏测试。
///
/// 验证查找栏与 CodeFindController 的 UI 绑定：关键字同步、
/// 匹配计数渲染、正则开关与错误提示、替换按钮驱动控制器更新。
///
/// 注意：testWidgets 的 FakeAsync 时钟不跨 isolate 传递搜索结果，
/// 因此涉及搜索结果的用例直接构造 CodeFindResult 注入查找控制器，
/// 搜索语义（匹配/正则/大小写）由 editor_provider_test 的纯 test 覆盖。
library widgets.find_replace_bar_test;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notepad/models/note_file.dart';
import 'package:notepad/providers/editor_provider.dart';
import 'package:notepad/providers/file_list_provider.dart';
import 'package:notepad/services/file_service.dart';
import 'package:notepad/widgets/find_replace_bar.dart';
import 'package:provider/provider.dart';
import 'package:re_editor/re_editor.dart';

void main() {
  late FileListProvider fileList;
  late EditorProvider editor;
  late CodeLineEditingController editingController;
  late CodeFindController findController;

  setUp(() {
    fileList = FileListProvider(fileService: FileService());
    fileList.loadFromDrafts([
      NoteFile(
        id: 'test',
        title: 'test.txt',
        content: 'aaa bbb aaa',
        isDirty: false,
        lastModified: DateTime.now(),
      ),
    ]);
    editor = EditorProvider();
    editingController = CodeLineEditingController.fromText('aaa bbb aaa');
    findController = CodeFindController(
      editingController,
      const CodeFindValue(
        option: CodeFindOption(
          pattern: '',
          caseSensitive: true,
          regex: false,
        ),
        replaceMode: false,
      ),
    );
    editor.attachEditor(
      fileId: 'test',
      findController: findController,
      // 模拟 EditorPanel 的冲刷行为：把控制器内容落回文件状态
      flush: () => fileList.updateContent('test', editingController.text),
    );
  });

  tearDown(() {
    findController.dispose();
    editingController.dispose();
  });

  /// 构造查找结果并注入查找控制器（绕过隔离 isolate）。
  ///
  /// [ranges] 为内容中的匹配区间（0-based）。
  void injectResult(List<List<int>> ranges, {bool dirty = false}) {
    findController.value = CodeFindValue(
      option: const CodeFindOption(
        pattern: 'aaa',
        caseSensitive: true,
        regex: false,
      ),
      replaceMode: false,
      result: CodeFindResult(
        index: 0,
        matches: ranges
            .map((r) => CodeLineSelection(
                  baseIndex: 0,
                  baseOffset: r[0],
                  extentIndex: 0,
                  extentOffset: r[1],
                ))
            .toList(),
        option: const CodeFindOption(
          pattern: 'aaa',
          caseSensitive: true,
          regex: false,
        ),
        codeLines: editingController.codeLines,
        dirty: dirty,
      ),
    );
  }

  Future<void> pumpBar(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FileListProvider>.value(value: fileList),
          ChangeNotifierProvider<EditorProvider>.value(value: editor),
        ],
        child: const MaterialApp(
          home: Scaffold(body: FindReplaceBar()),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('输入关键字应同步镜像与查找控制器输入', (tester) async {
    await pumpBar(tester);

    await tester.enterText(find.byType(TextField).first, 'aaa');
    await tester.pump();

    expect(editor.findText, 'aaa');
    expect(findController.findInputController.text, 'aaa');
  });

  testWidgets('有匹配结果时应显示 n/m 计数', (tester) async {
    await pumpBar(tester);
    injectResult([
      [0, 3],
      [8, 11],
    ]);
    await tester.pump();

    expect(find.text('1/2'), findsOneWidget);
  });

  testWidgets('无匹配结果应显示无匹配提示', (tester) async {
    await pumpBar(tester);
    editor.setFindText('zzz');
    findController.value = const CodeFindValue(
      option: CodeFindOption(
        pattern: 'zzz',
        caseSensitive: true,
        regex: false,
      ),
      replaceMode: false,
    );
    await tester.pump();

    expect(find.text('无匹配'), findsOneWidget);
  });

  testWidgets('正则开关应同步正则模式', (tester) async {
    await pumpBar(tester);

    await tester.tap(find.byTooltip('使用正则表达式'));
    await tester.pump();

    expect(editor.useRegex, true);
    expect(findController.value!.option.regex, true);
  });

  testWidgets('非法正则应显示错误提示', (tester) async {
    await pumpBar(tester);

    await tester.enterText(find.byType(TextField).first, '[');
    await tester.pump();
    await tester.tap(find.byTooltip('使用正则表达式'));
    await tester.pump();

    expect(find.text('正则错误'), findsOneWidget);
  });

  testWidgets('替换按钮应驱动查找控制器更新内容并落回文件', (tester) async {
    await pumpBar(tester);
    injectResult([
      [0, 3],
      [8, 11],
    ]);
    editor.setReplaceText('xxx');
    await tester.pump();

    await tester.tap(find.widgetWithText(TextButton, '替换'));
    await tester.pump();

    expect(editingController.text, 'xxx bbb aaa');
    editor.flushEditBuffer();
    await tester.pump();
    expect(fileList.activeFile!.content, 'xxx bbb aaa');
  });

  testWidgets('全部替换应更新所有匹配', (tester) async {
    await pumpBar(tester);
    injectResult([
      [0, 3],
      [8, 11],
    ]);
    editor.setReplaceText('xxx');
    await tester.pump();

    await tester.tap(find.widgetWithText(TextButton, '全部替换'));
    await tester.pump();

    expect(editingController.text, 'xxx bbb xxx');
    editor.flushEditBuffer();
    await tester.pump();
    expect(fileList.activeFile!.content, 'xxx bbb xxx');
  });

  testWidgets('无匹配时替换按钮应禁用', (tester) async {
    await pumpBar(tester);
    await tester.pump();

    final replaceButton = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '替换'),
    );
    final replaceAllButton = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '全部替换'),
    );
    expect(replaceButton.onPressed, isNull);
    expect(replaceAllButton.onPressed, isNull);
  });
}
