import 'package:flutter/material.dart';

/// Supplies workspace navigation to a destination's own app bar on phones.
class WorkspacePageChrome extends InheritedWidget {
  const WorkspacePageChrome({
    required this.title,
    required this.openDrawer,
    required super.child,
    super.key,
  });

  final String title;
  final VoidCallback openDrawer;

  @override
  bool updateShouldNotify(WorkspacePageChrome oldWidget) =>
      title != oldWidget.title || openDrawer != oldWidget.openDrawer;
}

class WorkspacePageScaffold extends StatelessWidget {
  const WorkspacePageScaffold({
    this.appBar,
    this.body,
    this.floatingActionButton,
    super.key,
  });

  final AppBar? appBar;
  final Widget? body;
  final Widget? floatingActionButton;

  @override
  Widget build(BuildContext context) {
    final chrome =
        context.dependOnInheritedWidgetOfExactType<WorkspacePageChrome>();
    return Scaffold(
      appBar: chrome == null
          ? appBar
          : AppBar(
              leading: IconButton(
                key: const Key('workspace-open-navigation'),
                tooltip: 'Open navigation',
                icon: const Icon(Icons.menu),
                onPressed: chrome.openDrawer,
              ),
              title: appBar?.title ?? Text(chrome.title),
              actions: appBar?.actions,
              bottom: appBar?.bottom,
            ),
      body: body,
      floatingActionButton: floatingActionButton,
    );
  }
}
