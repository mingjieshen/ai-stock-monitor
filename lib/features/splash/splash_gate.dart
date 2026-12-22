import 'package:material_ui/material_ui.dart';

/// Full-screen splash poster shown as the first Flutter frame while native
/// services bootstrap in the background.
///
/// The poster is rendered by Flutter itself so it works identically on every
/// Android ROM (the Android 12+ system splash cannot display full-bleed
/// images, and MIUI renders a black screen for transparent splash layers).
/// It fades into [child] once bootstrap finishes and a minimum display time
/// has elapsed, so the poster never just flashes.
class SplashGate extends StatefulWidget {
  const SplashGate({
    super.key,
    required this.bootstrap,
    required this.child,
  });

  /// Native-service bootstrap that runs while the poster is visible.
  /// Must never throw.
  final Future<void> Function() bootstrap;

  /// The main UI revealed after the splash.
  final Widget child;

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate> {
  bool _ready = false;

  /// Minimum time the poster stays visible.
  static const _minDisplay = Duration(milliseconds: 900);

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final minimum = Future<void>.delayed(_minDisplay);
    try {
      await widget.bootstrap();
    } catch (error, stackTrace) {
      debugPrint('SplashGate: bootstrap failed: $error\n$stackTrace');
    }
    await minimum;
    if (mounted) {
      setState(() => _ready = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 350),
      child: _ready ? widget.child : const _SplashPoster(),
    );
  }
}

/// The poster: background color matches the image edges so scaling on any
/// screen ratio never shows seams.
class _SplashPoster extends StatelessWidget {
  const _SplashPoster();

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF02071F),
      child: SizedBox.expand(
        child: Image.asset(
          'assets/splash/splash.jpg',
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) =>
              const SizedBox.shrink(),
        ),
      ),
    );
  }
}
