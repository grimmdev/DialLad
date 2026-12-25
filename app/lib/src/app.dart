import 'package:flutter/material.dart';
import 'package:ooma_client/ooma_client.dart';

import 'state/app_controller.dart';
import 'ui/home_shell.dart';
import 'ui/login_screen.dart';

class DialLadApp extends StatefulWidget {
  const DialLadApp({super.key});

  @override
  State<DialLadApp> createState() => _DialLadAppState();
}

class _DialLadAppState extends State<DialLadApp> with WidgetsBindingObserver {
  late final AppController _controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AppController();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _controller.session != null &&
        _controller.callState == CallState.idle) {
      _controller.connectSip();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final seed = _controller.seedColor;
        return MaterialApp(
          title: 'DialLad',
          debugShowCheckedModeBanner: false,
          themeMode: _controller.themeMode,
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: seed,
              brightness: Brightness.light,
            ),
            useMaterial3: true,
          ),
          darkTheme: ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: seed,
              brightness: Brightness.dark,
            ),
            useMaterial3: true,
          ),
          home: _controller.session == null
              ? LoginScreen(controller: _controller)
              : HomeShell(controller: _controller),
        );
      },
    );
  }
}
