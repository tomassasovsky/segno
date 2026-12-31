import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Where the cable begins: an input, or what a track recorded.
class const BoardSource({
  required final CompanionIcons icon,
  required final String name,
  required final Color color,
  required final double size,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    spacing: 8,
    children: [
      DecoratedBox(
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF24242B), Color(0xFF1C1C23)],
          ),
          boxShadow: [
            BoxShadow(
              color: Color(0x73000000),
              offset: Offset(0, 10),
              blurRadius: 24,
            ),
          ],
        ),
        child: SizedBox.square(
          dimension: size,
          child: Center(child: CompanionIcon(icon, size: 44, color: color)),
        ),
      ),
      Text(
        name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: context.type.button.copyWith(color: context.colors.ink),
      ),
    ],
  );
}
