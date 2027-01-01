import 'dart:ui' as ui;

import 'package:deskconn_mobile_app/theme/overlay.dart';
import 'package:deskconn_mobile_app/theme/type_scale.dart';
import 'package:material_ui/material_ui.dart';

class RecentApp {
  final String id;
  final String title;
  final IconData icon;
  final Color iconColor;
  final ui.Image? snapshot;

  const RecentApp({required this.id, required this.title, required this.icon, required this.iconColor, this.snapshot});
}

/// The running apps on the desktop, above the launcher: a row of previews in the order given, the most
/// recently used on the left. Tap a preview to resume its app, swipe it up to close it.
class RecentsStrip extends StatelessWidget {
  static const double _titleHeight = 28;

  /// A preview's width on a screen [screenWidth] wide: two across with a third peeking, so the row
  /// reads as one that scrolls; no wider than a phone's on a tablet.
  static double cardWidth(double screenWidth) => (screenWidth * 0.44).clamp(120.0, 220.0);

  /// Taller than wide, showing the top of the app: its header and first lines.
  static double cardHeight(double screenWidth) => cardWidth(screenWidth) * 1.3;

  /// The strip's height on a screen [screenWidth] wide, which the desktop keeps free above the
  /// launcher so the launcher never moves.
  static double heightFor(double screenWidth) => _titleHeight + cardHeight(screenWidth);

  final List<RecentApp> apps;
  final ValueChanged<String> onOpen;
  final ValueChanged<String> onClose;

  const RecentsStrip({super.key, required this.apps, required this.onOpen, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;

    // On a short screen, such as a phone on its side, the room above the launcher can be less than
    // the strip wants: the previews shrink to fit, keeping their shape, rather than overflow.
    return LayoutBuilder(
      builder: (context, box) {
        final stripHeight = heightFor(screenWidth).clamp(0.0, box.maxHeight);
        final height = (stripHeight - _titleHeight).clamp(0.0, cardHeight(screenWidth));
        // Too small to show anything useful: Apps, the launcher's dots and Back still reach the apps.
        if (height < _minCardHeight) return const SizedBox.shrink();
        final width = height / cardHeight(screenWidth) * cardWidth(screenWidth);
        return _strip(width, height, stripHeight);
      },
    );
  }

  static const double _minCardHeight = 48;

  Widget _strip(double width, double height, double stripHeight) {
    return SizedBox(
      height: stripHeight,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: apps.length,
        separatorBuilder: (_, _) => const SizedBox(width: 12),
        itemBuilder: (context, i) {
          final app = apps[i];
          return Dismissible(
            key: ValueKey(app.id),
            direction: DismissDirection.up,
            onDismissed: (_) => onClose(app.id),
            child: _RecentCard(app: app, width: width, height: height, onTap: () => onOpen(app.id)),
          );
        },
      ),
    );
  }
}

class _RecentCard extends StatelessWidget {
  final RecentApp app;
  final double width;
  final double height;
  final VoidCallback onTap;

  const _RecentCard({required this.app, required this.width, required this.height, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final snapshot = app.snapshot;

    return Semantics(
      button: true,
      label: 'Resume ${app.title}',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: width,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(color: app.iconColor, borderRadius: BorderRadius.circular(6)),
                    child: Icon(app.icon, size: 13, color: DeskconnOverlay.foreground),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      app.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DeskconnText.labelStrong.copyWith(
                        color: DeskconnOverlay.foreground,
                        shadows: [Shadow(color: DeskconnOverlay.textShadow, blurRadius: 6)],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                width: width,
                height: height,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: DeskconnOverlay.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: DeskconnOverlay.outline),
                  boxShadow: [BoxShadow(color: DeskconnOverlay.shadow, blurRadius: 12, offset: const Offset(0, 4))],
                ),
                child: snapshot != null
                    ? RawImage(image: snapshot, fit: BoxFit.cover, alignment: Alignment.topCenter)
                    : Center(child: Icon(app.icon, size: 40, color: app.iconColor)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
