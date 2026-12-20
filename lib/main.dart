import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'features/editor/editor_page.dart';

void main() => runApp(const ProviderScope(child: MaskingEditorApp()));

class MaskingEditorApp extends StatelessWidget {
  const MaskingEditorApp({super.key});

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFF0E0E0F);
    return MaterialApp(
      title: 'Masking Editor',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: bg,
        colorScheme: const ColorScheme.dark(
          surface: bg,
          primary: Color(0xFFE8E8EA),
        ),
        useMaterial3: true,
      ),
      home: const EditorPage(),
    );
  }
}
