import 'package:flutter/widgets.dart';

/// Keeps a screen's content at a comfortable width on tablets, centred, while phones use their
/// full width.
class ContentWidth extends StatelessWidget {
  /// For lists of settings, cards and rows.
  static const double list = 640;

  /// For forms with a few fields.
  static const double form = 480;

  final double maxWidth;
  final Widget child;

  const ContentWidth({super.key, this.maxWidth = list, required this.child});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
